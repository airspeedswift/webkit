#!/usr/bin/env python3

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

"""Generate the wide16/wide32 Swift handler entry points.

The logic of every wide handler is written once in the interpreter/ handler files, generic over
OperandWidth (movW, binaryArithW, compareJumpW, getByIdW, ...). A function that
contains 'become' is never inlined, so each width needs its own named handler
that calls the specialized helper and dispatches; this script writes them
(generated/HandlerWideEntries.swift), their entry shims (generated/HandlerWideShims.inc, included by SwiftLLIntShims.s) and
prints the opcode list for LLIntData.cpp (SWIFT_LLINT_OPCODES_WIDE).
Usage: scripts/generate-entries.py   (writes next to itself)"""
import os, re

# The opcode handlers go in their own section, one contiguous range the sampling profiler takes as interpreter code,
# as it takes the asm LLInt's (LLInt::isSwiftLLIntPC): in it x29 is the CallFrame and x0 the bytecode offset
# throughout, which scripts/check-handler-section.py checks on every build. The handlers of these opcodes set up a
# native frame (they call C or Swift helpers directly) or reuse x0, so they stay in __text. A slow-call handler
# (body7 'slowcall7', the cores' 'direct') of an opcode not listed here calls its C slow path from a cold tail
# instead (slow_tail), entered with become, so the handler itself is frameless.
OUTSIDE_HANDLER_SECTION = {'create_rest', 'instanceof', 'new_func', 'new_func_exp', 'switch_string', 'tail_call'}
HANDLER_SECTION = '@section("__TEXT,__swift_llint,regular,pure_instructions")'


def in_handler_section(text):
    def place(m):
        op = re.sub(r'_wide(16|32)$', '', m.group(1))
        return m.group(0) if op in OUTSIDE_HANDLER_SECTION else HANDLER_SECTION + '\n' + m.group(0)
    return re.sub(r'^@_silgen_name\("swift_llint_op_(\w+?)"\)$', place, text, flags=re.M)


HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))  # llint/swift
_cxx_lists = {}  # name -> 'macro(...) macro(...)': the opcode lists LLIntData.cpp / LLIntSwiftReturnLocations.h use
def _cxx(name, items):
    _cxx_lists[name] = items
    print('#define %s(macro) %s' % (name, items))
GEN = os.path.join(HERE, 'generated')
ARGS4 = '_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask'
ARGS9 = ARGS4 + ',\n    _ pc: UInt, _ cfr: CallFrame, _ table: DispatchTable, _ x23: CodeBlockView, _ x24: UnlinkedCodeBlockView'
ARGS = ARGS9 + ', _ bounds: LLIntBounds'
PASS = 'md, pb, numberTag, notCellMask, pc, cfr, table, x23, x24'
NEXT = 'md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, bounds'
DISPATCH = '  become table[pb.stream(bounds).u8(next)](%s)' % NEXT
DISPATCH_RELOAD = ('  let rb = LLIntBounds(x23, x24)\n'
                   '  become table[pb.stream(rb).u8(next)](md, pb, numberTag, notCellMask, next, cfr, table, x23, x24, rb)')


# The interpreter helpers that take the handler's NotCellMask, a stack pointer or another register value on trust are
# @unsafe (check-unsafe-boundary.py), so a generated call of one writes `unsafe`: found here by reading their
# declarations from interpreter/, so the generated files follow when a helper gains or loses the mark.
def _unsafe_helpers():
    import glob
    names = set()
    for f in glob.glob(os.path.join(HERE, 'interpreter', '*.swift')):
        for m in re.finditer(r'^[ \t]*@unsafe\b[^\n]*?\bfunc\s+(\w+)|^[ \t]*@unsafe\b[^\n]*\n(?:[ \t]*@[^\n]*\n)*[^\n]*?\bfunc\s+(\w+)',
                             open(f).read(), re.M):
            names.add(m.group(1) or m.group(2))
    return names
UNSAFE_HELPERS = _unsafe_helpers()


def mark_unsafe_calls(text):
    if not UNSAFE_HELPERS:
        return text
    return re.sub(r'(?<![\w.])(?<!unsafe )(%s)\(' % '|'.join(sorted(UNSAFE_HELPERS)), r'unsafe \1(', text)


def write_if_changed(path, text):
    if not os.path.exists(path) or open(path).read() != text:
        open(path, 'w').write(text)
COMPARE = {'jless': ('.less', 'false'), 'jlesseq': ('.lessEq', 'false'), 'jgreater': ('.greater', 'false'),
           'jgreatereq': ('.greaterEq', 'false'), 'jnless': ('.less', 'true'), 'jnlesseq': ('.lessEq', 'true'),
           'jngreater': ('.greater', 'true'), 'jngreatereq': ('.greaterEq', 'true')}
# (opcode, kind)
OPS = [(o, 'compare') for o in COMPARE] + [('jmp', 'jmp'), ('jtrue', 'truth'), ('jfalse', 'truth'),
       ('jeq', 'eq'), ('jneq', 'eq'), ('jstricteq', 'stricteq'), ('jnstricteq', 'stricteq'),
       ('mov', 'mov'), ('add', 'arith'), ('sub', 'arith'), ('mul', 'arith'), ('get_by_id', 'getbyid'),
       ('get_by_val', 'getbyval'), ('put_by_id', 'putbyid'), ('resolve_scope', 'resolvescope'),
       ('get_from_scope', 'getfromscope'), ('ret', 'ret'),
       ('new_object', 'slowcall'), ('create_lexical_environment', 'slowcall'), ('in_by_val', 'slowcall'),
       ('switch_string', 'slowjump'),
       ('bitand', 'bitop'), ('bitor', 'bitop'), ('bitxor', 'bitop'), ('lshift', 'bitop'), ('rshift', 'bitop'),
       ('urshift', 'bitop')]
WIDTHS = [('wide16', 'Wide16'), ('wide32', 'Wide32')]
# Opcodes generated at all three widths (narrow included; Narrow is the
# third OperandWidth), and four more at the wide widths only (their narrow
# handlers are hand-written: jeq_null/jneq_null and call/call_ignore_result).
SLOWCALL7 = ('create_this typeof typeof_is_object strcat new_array new_array_buffer new_func new_func_exp new_reg_exp '
             'create_direct_arguments create_scoped_arguments create_rest spread').split()
OPS_GENERIC = [(o, 'slowcall7') for o in SLOWCALL7] + [
    ('less', 'cmpvalue'), ('lesseq', 'cmpvalue'), ('greater', 'cmpvalue'), ('greatereq', 'cmpvalue'),
    ('not', 'not'), ('negate', 'negate'), ('bitnot', 'bitnot'),
    ('is_number', 'typetest'), ('is_object', 'typetest'), ('is_cell_with_type', 'typetest'),
    ('typeof_is_undefined', 'typetest'), ('typeof_is_function', 'typetest'), ('eq_null', 'typetest'),
    ('neq_null', 'typetest'), ('argument_count', 'argcount'), ('to_primitive', 'toprimitive'),
    ('to_property_key_or_number', 'toprimitive'), ('check_tdz', 'checktdz'), ('jneq_ptr', 'jneqptr'),
    ('switch_imm', 'switchimm'), ('instanceof', 'instanceof'), ('construct', 'call')]
WIDE_FORMS_OF_HAND_HANDLERS = [('jeq_null', 'eqnulljump'), ('jneq_null', 'eqnulljump'), ('call', 'call'), ('call_ignore_result', 'call')]
# Operand counts (Bytecodes.h) of the value opcodes whose wrapper computes the next pc.
NOPS = {'less': 3, 'lesseq': 3, 'greater': 3, 'greatereq': 3, 'not': 2, 'negate': 4, 'bitnot': 3, 'is_number': 2,
        'is_object': 2, 'is_cell_with_type': 3, 'typeof_is_undefined': 2, 'typeof_is_function': 2, 'eq_null': 2,
        'neq_null': 2, 'argument_count': 1, 'to_primitive': 2, 'to_property_key_or_number': 2, 'check_tdz': 1}
TYPETEST = {'is_number': 'isNumber', 'is_object': 'isObject', 'is_cell_with_type': 'isCellWithType',
            'typeof_is_undefined': 'typeofIsUndefined', 'typeof_is_function': 'typeofIsFunction', 'eq_null': 'eqNull',
            'neq_null': 'neqNull'}
CMP7 = {'less': '.less', 'lesseq': '.lessEq', 'greater': '.greater', 'greatereq': '.greaterEq'}
# call kind: opcode ID, metadata size, array profile, callee / argc / argv / metadataID operand.
CALLS7 = {'call': (27, 96, 'true', 2, 3, 4, 6), 'call_ignore_result': (28, 96, 'true', 1, 2, 3, 4),
          'construct': (12, 80, 'false', 2, 3, 4, 6)}
ALLW = [('', 'Narrow')] + WIDTHS
# Op_tail_call (frame slide in Swift, TailCallsAndValueOps.swift tailCallW), the next
# value opcodes by exits (p7/rank-p7b1.md), and more slow-path-only opcodes; all
# three widths.
SLOWFN8 = {'new_array_with_size': ('llint_slow_path_new_array_with_size', 3), 'define_data_property': ('slow_path_define_data_property', 4), 'create_cloned_arguments': ('llint_slow_path_create_cloned_arguments', 1), 'put_getter_setter_by_id': ('llint_slow_path_put_getter_setter_by_id', 5), 'del_by_id': ('llint_slow_path_del_by_id', 4), 'del_by_val': ('llint_slow_path_del_by_val', 4), 'create_generator': ('slow_path_create_generator', 3), 'new_array_with_spread': ('slow_path_new_array_with_spread', 4), 'new_promise': ('slow_path_new_promise', 1), 'create_promise': ('slow_path_create_promise', 3), 'create_async_generator': ('slow_path_create_async_generator', 3), 'new_generator_func': ('llint_slow_path_new_generator_func', 3), 'new_generator_func_exp': ('llint_slow_path_new_generator_func_exp', 3), 'new_async_func': ('llint_slow_path_new_async_func', 3), 'new_async_func_exp': ('llint_slow_path_new_async_func_exp', 3), 'new_async_generator_func': ('llint_slow_path_new_async_generator_func', 3), 'new_async_generator_func_exp': ('llint_slow_path_new_async_generator_func_exp', 3), 'new_generator': ('slow_path_new_generator', 1), 'new_async_function_generator': ('slow_path_new_async_function_generator', 1), 'define_accessor_property': ('slow_path_define_accessor_property', 5), 'get_by_val_with_this': ('slow_path_get_by_val_with_this', 6), 'put_by_id_with_this': ('slow_path_put_by_id_with_this', 5), 'put_by_val_with_this': ('slow_path_put_by_val_with_this', 5), 'get_by_id_with_this': ('llint_slow_path_get_by_id_with_this', 5), 'is_callable': ('slow_path_is_callable', 2), 'is_constructor': ('slow_path_is_constructor', 2), 'has_private_name': ('llint_slow_path_has_private_name', 3), 'has_private_brand': ('llint_slow_path_has_private_brand', 3), 'put_getter_by_id': ('llint_slow_path_put_getter_by_id', 4), 'put_setter_by_id': ('llint_slow_path_put_setter_by_id', 4), 'put_getter_by_val': ('llint_slow_path_put_getter_by_val', 4), 'put_setter_by_val': ('llint_slow_path_put_setter_by_val', 4), 'set_function_name': ('llint_slow_path_set_function_name', 2), 'push_with_scope': ('slow_path_push_with_scope', 3), 'new_array_with_species': ('slow_path_new_array_with_species', 5), 'save_generator_locals': ('llint_slow_path_save_generator_locals', 4), 'restore_generator_locals': ('llint_slow_path_restore_generator_locals', 4)}
OPS_VALUE_ITER = [('tail_call', 'tailcall'), ('get_argument', 'getargument'), ('get_internal_field', 'getinternalfield'),
        ('put_internal_field', 'putinternalfield'), ('get_from_arguments', 'getfromarguments'),
        ('put_to_arguments', 'puttoarguments'), ('get_parent_scope', 'getparentscope'),
        ('get_prototype_of', 'getprototypeof'), ('to_string', 'tostring'), ('to_object', 'toobject'),
        ('to_number', 'tonumber'), ('is_empty', 'typetest8'), ('is_boolean', 'typetest8'),
        ('is_undefined_or_null', 'typetest8'), ('jeq_ptr', 'jeqptr')] + [(o, 'slowcall7') for o in SLOWFN8]
NOPS.update({'get_argument': 3, 'get_internal_field': 4, 'put_internal_field': 3, 'get_from_arguments': 4,
             'put_to_arguments': 3, 'get_parent_scope': 2, 'get_prototype_of': 3, 'to_string': 2, 'to_object': 4,
             'to_number': 3, 'is_empty': 2, 'is_boolean': 2, 'is_undefined_or_null': 2})
TYPETEST8 = {'is_empty': 'isEmpty', 'is_boolean': 'isBoolean', 'is_undefined_or_null': 'isUndefinedOrNull'}
# The next opcodes by exits. Calls: super_construct (op_construct's
# set-up behind the cached-callee prologue), the varargs calls (two C calls and the sp writes in an
# asm stub, SwiftLLIntShims.s SWIFT_VARARGS, then the link here), iterator_open / iterator_next (their generic
# Symbol.iterator / next() calls); all reach the asm's own _js_trampoline_<op> call instruction.
CALLS8 = {'super_construct': (13, 88, 'false', 2, 3, 4, 6)}
# varargs: opcode ID, metadata size, metadataID operand, frame-size C function, call C function.
VARARGS8 = {'call_varargs': (1, 80, 8, 'llint_slow_path_size_frame_for_varargs', 'llint_slow_path_call_varargs'),
            'call_varargs_with_spread': (2, 80, 9, 'llint_slow_path_size_frame_for_varargs_with_spread',
                                         'llint_slow_path_call_varargs_with_spread'),
            'construct_varargs': (4, 80, 8, 'llint_slow_path_size_frame_for_varargs', 'llint_slow_path_construct_varargs'),
            'super_construct_varargs': (5, 88, 8, 'llint_slow_path_size_frame_for_varargs',
                                        'llint_slow_path_super_construct_varargs')}
OPS_VALUE_ITER_EXTRA = [('super_construct', 'call8')] + [(o, 'varargs') for o in VARARGS8] + [
    ('switch_char', 'switchchar'), ('get_property_enumerator', 'enum'), ('enumerator_next', 'enum'),
    ('enumerator_get_by_val', 'enum'), ('enumerator_put_by_val', 'enum'), ('enumerator_in_by_val', 'enum'),
    ('enumerator_has_own_property', 'enum'), ('iterator_open', 'iteropen'), ('iterator_next', 'iternext')]
OPS_VALUE_ITER = OPS_VALUE_ITER + OPS_VALUE_ITER_EXTRA
# The last opcodes the counting runs reach in asm, at all three widths; generated AFTER
# everything else in generated/HandlerWideEntries.swift so no existing handler moves, and listed in SWIFT_LLINT_OPCODES_P8 (no new
# C++ macro). in_by_id: its asm handler is only the C call. tail_call_varargs: the counter, the varargs asm stub
# (SWIFT_VARARGS, as call_varargs), then the link and op_tail_call's frame slide
# (interpreter/EnumeratorsAndIterators.swift tailCallVarargsLinkW). call_direct_eval: the C call, then the asm's call (SWIFT_CALL_EVAL_TAIL).
# async_iterator_open / async_iterator_next: as iterator_open / iterator_next's generic call. iterator_close_check:
# the fast-array / fast-string sentinel checks.
OPS_CALLS_ITERATORS = [('in_by_id', 'slowcall7'), ('tail_call_varargs', 'tailvarargs'), ('call_direct_eval', 'directeval'),
         ('async_iterator_open', 'asynciteropen'), ('async_iterator_next', 'asynciternext'),
         ('iterator_close_check', 'closecheck')]
TAILVARARGS11 = ('llint_slow_path_size_frame_for_varargs', 'llint_slow_path_tail_call_varargs')
NOPS.update({'get_property_enumerator': 2, 'enumerator_next': 6, 'enumerator_get_by_val': 8,
             'enumerator_put_by_val': 8, 'enumerator_in_by_val': 7, 'enumerator_has_own_property': 7})
ENUM8 = {'get_property_enumerator': 'getPropertyEnumeratorW(%s.self, pc, cfr, x23, pb, notCellMask)',
         'enumerator_next': 'enumeratorNextW(%s.self, pc, cfr, x23, md, pb, numberTag, notCellMask)',
         'enumerator_get_by_val': 'enumeratorGetByValW(%s.self, pc, cfr, x23, md, pb, numberTag, notCellMask)',
         'enumerator_put_by_val': 'enumeratorPutByValW(%s.self, pc, cfr, x23, md, pb, numberTag, notCellMask)',
         'enumerator_in_by_val': 'enumeratorHasW(%s.self, opcodeID: 44, pc, cfr, x23, md, pb, notCellMask)',
         'enumerator_has_own_property': 'enumeratorHasW(%s.self, opcodeID: 45, pc, cfr, x23, md, pb, notCellMask)'}
# The C slow path that is the whole asm handler of each slowcall7 opcode, and its operand count.
# slowcall7 opcodes with an inline fast path tried before the C call.
FAST7 = {'create_this': 'createThisW(%s.self, pc, cfr, x23, md, pb, notCellMask, bounds)',
         'create_direct_arguments': 'createDirectArgumentsW(%s.self, pc, cfr, x23, pb)',
         'new_array': 'newArrayW(%s.self, pc, cfr, x23, md, pb, numberTag, bounds)',
         'new_func': 'newFunctionW(%s.self, isExpression: false, pc, cfr, x23, pb)',
         'new_func_exp': 'newFunctionW(%s.self, isExpression: true, pc, cfr, x23, pb)',
         'typeof_is_object': 'typeofIsObjectW(%s.self, pc, cfr, x23, pb, numberTag, notCellMask)',
         'new_array_buffer': 'newArrayBufferW(%s.self, pc, cfr, x23, md, pb, notCellMask)',
         'new_array_with_size': 'newArrayWithSizeW(%s.self, pc, cfr, x23, md, pb, numberTag)',
         'new_reg_exp': 'newRegExpW(%s.self, pc, cfr, x23, pb, numberTag)',
         'create_lexical_environment': 'createLexicalEnvironmentW(%s.self, pc, cfr, x23, pb, notCellMask)',
         'strcat': 'strcatW(%s.self, pc, cfr, x23, pb, notCellMask, bounds)',
         'typeof': 'typeofW(%s.self, pc, cfr, x23, pb, numberTag, notCellMask, bounds)',
         'create_rest': 'createRestW(%s.self, pc, cfr, x23, pb, numberTag)',
         'is_callable': 'isCallableW(%s.self, pc, cfr, x23, pb, notCellMask)',
         'create_cloned_arguments': 'createClonedArgumentsW(%s.self, pc, cfr, x23, pb, numberTag, notCellMask)'}
SLOWFN7 = {'create_this': ('slow_path_create_this', 4), 'typeof': ('slow_path_typeof', 2),
           'typeof_is_object': ('slow_path_typeof_is_object', 2), 'strcat': ('slow_path_strcat', 3),
           'new_array': ('llint_slow_path_new_array', 5), 'new_array_buffer': ('slow_path_new_array_buffer', 4),
           'new_func': ('llint_slow_path_new_func', 3), 'new_func_exp': ('llint_slow_path_new_func_exp', 3),
           'new_reg_exp': ('llint_slow_path_new_reg_exp', 2),
           'create_direct_arguments': ('llint_slow_path_create_direct_arguments', 1),
           'create_scoped_arguments': ('llint_slow_path_create_scoped_arguments', 2),
           'create_rest': ('slow_path_create_rest', 2), 'spread': ('slow_path_spread', 2),
           'new_object': ('llint_slow_path_new_object', 3),
           'create_lexical_environment': ('llint_slow_path_create_lexical_environment', 4),
           'in_by_val': ('llint_slow_path_in_by_val', 4)}
SLOWFN7.update(SLOWFN8)
SLOWFN7['in_by_id'] = ('llint_slow_path_in_by_id', 3)


def sfx(w):
    return '_' + w if w else ''


def slow(w):
    return 'llintSlow' + (camel(w) if w else 'Narrow')


def asm(w):
    return 'llintAsm' + (camel(w) if w else '')


# op_tail_call's two asm tails (SwiftLLIntShims.s), fed from a tailCallW / tailCallVarargsLinkW result t.
TAIL_BECOME = ('  if _slowPath(t.copy) {\n'
               '    become llintTailCallTailCopy(t.end, t.callee, t.linked, t.x2, t.destination, t.src, t.callerFrame, t.sp, t.returnPC)\n  }\n'
               '  become llintTailCallTail(pb, t.callee, t.linked, t.x2, t.destination, cfr, t.callerFrame, t.sp, t.returnPC)\n')


# The cold tails of the slow-call handlers in the handler section (body7), emitted after everything else.
SLOW_TAILS = []


def slow_tail(op, w, W, f, n):
    """The C slow path f of op (n operands) called directly, then the dispatch from the pc it returns: the frame
    the call needs is this function's, not the handler's."""
    return ('@_silgen_name("swift_llint_slow_direct_%s%s")\n@convention(preserve: "x19-x24,d8-d15")\n'
            '@inline(never)\nfunc llintSlowDirect_%s(%s) {\n'
            '  guard let p = callSlowPath(%s, pc, cfr, pb) else { become llintThrow(%s) }\n'
            '  let next = p &+ %s.length(%d)\n%s\n}\n' % (op, sfx(w), tail_name(op, w), ARGS9, f, PASS, W, n, DISPATCH_RELOAD))


def body7(op, kind, w, W):
    p7 = ('  switch %%s {\n  case .done: break\n  case .slow: become %s(%s)\n  case .asm: become %s(%s)\n  }\n'
          '  let next = pc &+ %s.length(%%d)\n%s\n') % (slow(w), PASS, asm(w), PASS, W, DISPATCH)
    if kind == 'slowcall7' and op not in OUTSIDE_HANDLER_SECTION:
        # The C call in a cold tail of its own (slow_tail), so the handler has no frame and sits in the handler section.
        f, n = SLOWFN7[op]
        SLOW_TAILS.append(slow_tail(op, w, W, f, n))
        fast = ''
        if op in FAST7:  # an inline fast path first; false falls through to the tail
            fast = ('  if %s {\n    let next = pc &+ %s.length(%d)\n  %s\n  }\n') % (FAST7[op] % W, W, n, DISPATCH)
        else:
            fast = '  let _ = bounds\n'
        return '%s  canaryTrap()\n  become llintSlowDirect_%s(%s)\n' % (fast, tail_name(op, w), PASS)
    if kind == 'slowcall7':  # the C call made directly (reload bounds after C call instead of spilling x0..x2)
        f, n = SLOWFN7[op]
        fast = ''
        if op in FAST7:  # an inline fast path first; false falls through to the C call
            fast = ('  if %s {\n    let next = pc &+ %s.length(%d)\n  %s\n  }\n') % (FAST7[op] % W, W, n, DISPATCH)
            return ('  canaryTrap()\n%s  guard let p = callSlowPath(%s, pc, cfr, pb) else { become llintThrow(%s) }\n'
                    '  let next = p &+ %s.length(%d)\n%s\n') % (fast, f, PASS, W, n, DISPATCH_RELOAD)
        return ('  let _ = bounds\n  canaryTrap()\n  guard let p = callSlowPath(%s, pc, cfr, pb) else { become llintThrow(%s) }\n'
                '  let next = p &+ %s.length(%d)\n%s\n') % (f, PASS, W, n, DISPATCH_RELOAD)
    if kind == 'cmpvalue':
        return p7 % ('compareValueW(%s.self, %s, pc, cfr, x23, pb, numberTag, bounds)' % (W, CMP7[op]), NOPS[op])
    if kind == 'not':
        return p7 % ('notW(%s.self, pc, cfr, x23, pb, numberTag, notCellMask, bounds)' % W, NOPS[op])
    if kind == 'negate':
        return p7 % ('negateW(%s.self, pc, cfr, x23, x24, pb, numberTag, bounds)' % W, NOPS[op])
    if kind == 'bitnot':
        return p7 % ('bitnotW(%s.self, pc, cfr, x23, pb, numberTag, bounds)' % W, NOPS[op])
    if kind == 'typetest':
        return p7 % ('typeTestW(%s.self, .%s, pc, cfr, x23, pb, numberTag, notCellMask, bounds)' % (W, TYPETEST[op]), NOPS[op])
    if kind == 'argcount':
        return p7 % ('argumentCountW(%s.self, pc, cfr, x23, pb, numberTag, bounds)' % W, NOPS[op])
    if kind == 'toprimitive':
        return p7 % ('toPrimitiveW(%s.self, propertyKeyOrNumber: %s, pc, cfr, x23, pb, numberTag, notCellMask, bounds)'
                     % (W, 'true' if op.endswith('number') else 'false'), NOPS[op])
    if kind == 'checktdz':
        return p7 % ('checkTdzW(%s.self, pc, cfr, x23, pb, bounds)' % W, NOPS[op])
    if kind == 'tailcall':
        return ('  guard let t = tailCallW(%s.self, pc, cfr, x23, x24, md, pb, notCellMask) else { become llintTailCallReplace%s(%s) }\n'
                % (W, camel(w), PASS) + TAIL_BECOME)
    P8 = {'getargument': 'getArgumentW(%s.self, pc, cfr, x23, md, pb, numberTag)',
          'getinternalfield': 'getInternalFieldW(%s.self, pc, cfr, x23, md, pb, numberTag)',
          'putinternalfield': 'putInternalFieldW(%s.self, pc, cfr, x23, pb, numberTag, notCellMask)',
          'getfromarguments': 'getFromArgumentsW(%s.self, pc, cfr, x23, md, pb, numberTag)',
          'puttoarguments': 'putToArgumentsW(%s.self, pc, cfr, x23, pb, numberTag, notCellMask)',
          'getparentscope': 'getParentScopeW(%s.self, pc, cfr, x23, pb)',
          'getprototypeof': 'getPrototypeOfW(%s.self, pc, cfr, x23, md, pb, notCellMask)',
          'tostring': 'toStringW(%s.self, pc, cfr, x23, pb, numberTag, notCellMask)',
          'toobject': 'toObjectW(%s.self, pc, cfr, x23, md, pb, notCellMask)',
          'tonumber': 'toNumberW(%s.self, pc, cfr, x23, x24, pb, numberTag, bounds)'}
    if kind in P8 and op in DIRECTSLOW8:
        # b4: the slow case of these is common (a template literal's number, `+s`), so it is a direct call in a
        # cold tail of its own (no table, no second indirect branch), as the slow-path-only ones have.
        return ('  switch %s {\n  case .done: break\n  case .slow: become llintSlowDirect_%s(%s)\n  case .asm: become %s(%s)\n  }\n'
                '  let next = pc &+ %s.length(%d)\n%s\n') % (P8[kind] % W, tail_name(op, w), PASS, asm(w), PASS, W, NOPS[op], DISPATCH)
    if kind in P8 and op in BARRIER_TAILS:
        # a black base after the store (storeWithBarrier's P7.asm) -> the barrier in a cold tail
        return p7.replace('become %s(%s)\n  }' % (asm(w), PASS), 'become llintBarrier12_%s(%s)\n  }' % (tail_name(op, w), PASS)) % (P8[kind] % W, NOPS[op])
    if kind in P8:
        return p7 % (P8[kind] % W, NOPS[op])
    if kind == 'typetest8':
        return p7 % ('typeTest8W(%s.self, .%s, pc, cfr, x23, pb)' % (W, TYPETEST8[op]), NOPS[op])
    if kind == 'jeqptr':
        return ('  guard let next = jeqPtrW(%s.self, pc, cfr, x23, pb) else { become llintJumpOutOfLine(%s) }\n%s\n'
                % (W, PASS, DISPATCH))
    if kind in ('call8', 'varargs', 'iteropen', 'iternext', 'switchchar', 'enum'):
        return body8(op, kind, w, W)
    if kind in ('tailvarargs', 'directeval', 'asynciteropen', 'asynciternext', 'closecheck'):
        return body11(op, kind, w, W)
    if kind == 'jneqptr':
        return ('  guard let next = jneqPtrW(%s.self, pc, cfr, x23, md, pb, bounds) else { become llintJumpOutOfLine(%s) }\n%s\n'
                % (W, PASS, DISPATCH))
    if kind == 'eqnulljump':
        return ('  guard let t = eqNullJumpW(%s.self, jumpIfNull: %s, pc, cfr, x23, pb, notCellMask, bounds) else { become %s(%s) }\n'
                '  guard let next = t else { become llintJumpOutOfLine(%s) }\n%s\n'
                % (W, 'true' if op == 'jeq_null' else 'false', asm(w), PASS, PASS, DISPATCH))
    if kind == 'switchimm':
        return ('  guard let next = switchImmW(%s.self, pc, cfr, x23, x24, pb, numberTag, bounds) else { become llintSlowDirect_SwitchImm(%s) }\n%s\n'
                % (W, PASS, DISPATCH))
    if kind == 'instanceof':
        return ('  guard let p = instanceofW(%s.self, pc, cfr, x23, md, pb, numberTag, notCellMask) else { become llintThrow(%s) }\n'
                '  let next = p &+ %s.length(7)\n%s\n' % (W, PASS, W, DISPATCH_RELOAD))
    if kind == 'call':
        oid, size, ap, ce, ac, av, mi = CALLS7[op]
        t = camel(op) + camel(w) if w else camel(op)
        return ('  let c = setUpCallW(%s.self, pc, cfr, x23, md, pb, notCellMask, bounds, opcodeID: %d, metadataSize: %d,\n'
                '                     arrayProfile: %s, calleeAt: %d, argcAt: %d, argvAt: %d, metadataAt: %d)\n'
                '  if _fastPath(c.monomorphic) {\n'
                '    become llintCallTail7_%s(md, pb, numberTag, notCellMask, c.destination, cfr, table, c.frame, c.callLinkInfo)\n  }\n'
                '  become llintCallTailLinkInfo7_%s(md, pb, numberTag, notCellMask, c.destination, cfr, table, c.frame, c.callLinkInfo)\n'
                % (W, oid, size, ap, ce, ac, av, mi, t, t))
    raise Exception(kind)


def body11(op, kind, w, W):
    t = tail_name(op, w)
    if kind == 'tailvarargs':
        return ('  guard tailCallCounter(cfr, x23, x24) else { become llintTailCallVarargsReplace%s(%s) }\n  canaryTrap()\n'
                '  become llintVarargs_%s(%s)\n') % (camel(w), PASS, t, PASS)
    if kind == 'directeval':  # the C call in a tail (extra11), so the handler is frameless
        return '  let _ = bounds\n  become llintDirectEval_%s(%s)\n' % (t, PASS)
    if kind == 'asynciteropen':  # the C call and the generic call in a tail (extra11)
        return '  let _ = bounds\n  become llintIterOpenSlow_%s(%s)\n' % (t, PASS)
    if kind == 'asynciternext':
        return ('  if asyncIteratorNextIsDriverW(%s.self, pc, cfr, pb, notCellMask) { become llintSlowDirect_%s(%s) }\n'
                '  let c = asyncIteratorNextGenericW(%s.self, pc, cfr, x23, md, pb)\n' % (W, t, PASS, W)
                + call_tail_become(op, w))
    if kind == 'closecheck':
        return ('  let o = iteratorCloseCheckW(%s.self, pc, cfr, x23, md, pb)\n' % W
                + jump_tail('llintSlowDirect_' + t))
    raise Exception(kind)


# The cold tails and asm-stub declarations of the OPS_CALLS_ITERATORS handlers (after them, per width).
DIRECTSLOW11 = {'async_iterator_next': ('llint_slow_path_async_iterator_next_with_driver', 8),
                'iterator_close_check': ('slow_path_iterator_close_check', 5)}

def extra11(w, W):
    out = []
    for op, (f, n) in DIRECTSLOW11.items():
        out.append('@_silgen_name("swift_llint_slow_direct_%s%s")\n@convention(preserve: "x19-x24,d8-d15")\n'
                   '@inline(never)\nfunc llintSlowDirect_%s(%s) {\n'
                   '  guard let p = callSlowPath(%s, pc, cfr, pb) else { become llintThrow(%s) }\n'
                   '  let next = p &+ %s.length(%d)\n%s\n}\n' % (op, sfx(w), tail_name(op, w), ARGS9, f, PASS, W, n, DISPATCH_RELOAD))
    # call_direct_eval's C call and async_iterator_open's whole body, out of their handlers (body11).
    out.append('@_silgen_name("swift_llint_direct_eval%s")\n@convention(preserve: "x19-x24,d8-d15")\n'
               '@inline(never)\nfunc llintDirectEval_%s(%s) {\n'
               '  let r = callDirectEval(llint_slow_path_call_direct_eval%s, pc, cfr, pb)\n'
               '  become llintCallEvalTail%s(md, pb, numberTag, notCellMask, pc, cfr, table, r.code, r.frame)\n}\n'
               % (sfx(w), tail_name('call_direct_eval', w), ARGS9, sfx(w), camel(w)))
    out.append(iter_open_slow('async_iterator_open', w, W))
    t = tail_name('tail_call_varargs', w)
    out.append(varargs_pieces('op_tail_call_varargs%s' % sfx(w), t, TAILVARARGS11[0], TAILVARARGS11[1]))
    out.append('// x24 = the callee frame (SwiftLLIntShims.s SWIFT_VARARGS).\n'
               '@_silgen_name("swift_llint_varargs_link_op_tail_call_varargs%s")\n@convention(preserve: "x19-x24,d8-d15")\n'
               'func opVarargsLink%s(%s) {\n'
               '  let t = tailCallVarargsLinkW(%s.self, pc, cfr, x23, x24, md, pb)\n%s}\n'
               % (sfx(w), t, ARGS9.replace('UnlinkedCodeBlockView', 'CalleeFrameView'), W, TAIL_BECOME))
    return out


# The rare paths that handed back to the asm handler of the same instruction, as cold tails per width
# (interpreter/RarePaths.swift has the logic), generated after everything else. op_ret / op_tail_call / op_tail_call_varargs
# when the tier-up counter crosses zero (llint_replace, then the instruction), op_resolve_scope /
# op_get_from_scope's other resolve types, and the write barrier of a black base after put_internal_field /
# put_to_arguments / enumerator_put_by_val stored into it.
BARRIER_TAILS = {'put_internal_field': ('f.read(%s.reg(bs, pc, 1))', 3), 'put_to_arguments': ('f.read(%s.reg(bs, pc, 1))', 3),
             'enumerator_put_by_val': ('f.operandW(%s.self, bs, pc, 1)', 8)}

def extra12(w, W):
    out = []
    def fn(name, sil, body):
        out.append('@_silgen_name("%s")\n@convention(preserve: "x19-x24,d8-d15")\n@inline(never)\nfunc %s(%s) {\n%s}\n'
                   % (sil, name, ARGS9, body))
    C = camel(w)
    fn('llintRetReplace' + C, 'swift_llint_ret_replace' + sfx(w),
       '  countRarePath(RarePathCounter.retReplace, %s.bytes)\n'
       '  guard epilogueReplace(pc, cfr, x24, pb) else { become llintThrow(%s) }\n'
       '  become llintRetTail(md, pb, numberTag, notCellMask, pc, cfr, table, retValueW(%s.self, pc, cfr.open(x23), pb.stream(x24), numberTag), x24)\n'
       % (W, PASS, W))
    fn('llintTailCallReplace' + C, 'swift_llint_tail_call_replace' + sfx(w),
       '  countRarePath(RarePathCounter.tailCallReplace, %s.bytes)\n'
       '  guard epilogueReplace(pc, cfr, x24, pb) else { become llintThrow(%s) }\n'
       '  let t = tailCallW(%s.self, pc, cfr, x23, x24, md, pb, notCellMask, checkCounter: false)!\n' % (W, PASS, W) + TAIL_BECOME)
    fn('llintTailCallVarargsReplace' + C, 'swift_llint_tail_call_varargs_replace' + sfx(w),
       '  countRarePath(RarePathCounter.tailVarargsReplace, %s.bytes)\n'
       '  guard epilogueReplace(pc, cfr, x24, pb) else { become llintThrow(%s) }\n'
       '  become llintVarargs_%s(%s)\n' % (W, PASS, tail_name('tail_call_varargs', w), PASS))
    for op, nm, rare, f, n in (('resolve_scope', 'ResolveScope', 'resolveScopeRareW(%s.self, pc, cfr.open(x23), pb.stream(x24), x23, md)', 'slow_path_resolve_scope', 6),
                               ('get_from_scope', 'GetFromScope', 'getFromScopeRareW(%s.self, pc, cfr.open(x23), pb.stream(x24), x23, md, numberTag)', 'llint_slow_path_get_from_scope', 8)):
        fn('llint%sRare%s' % (nm, C), 'swift_llint_%s_rare%s' % (op, sfx(w)),
           '  if %s {\n    let next = pc &+ %s.length(%d)\n  %s\n  }\n'
           '  guard let p = callSlowPath(%s, pc, cfr, pb) else { become llintThrow(%s) }\n'
           '  let next = p &+ %s.length(%d)\n%s\n' % (rare % W, W, n, DISPATCH_RELOAD, f, PASS, W, n, DISPATCH_RELOAD))
    for op, (base, n) in BARRIER_TAILS.items():
        fn('llintBarrier12_' + tail_name(op, w), 'swift_llint_barrier_%s%s' % (op, sfx(w)),
           '  countRarePath(RarePathCounter.barrier, %s.bytes)\n  let bs = pb.stream(x24)\n  let f = cfr.open(x23)\n'
           '  unsafe cfr.writeBarrier(JSCellView(cell: %s))\n  let next = pc &+ %s.length(%d)\n  %s\n' % (W, base % W, W, n, DISPATCH_RELOAD))
    return out


def tail_name(op, w):
    return camel(op) + camel(w) if w else camel(op)


def call_tail_become(op, w):
    t = tail_name(op, w)
    return ('  if _fastPath(c.monomorphic) {\n'
            '    become llintCallTail7_%s(md, pb, numberTag, notCellMask, c.destination, cfr, table, c.frame, c.callLinkInfo)\n  }\n'
            '  become llintCallTailLinkInfo7_%s(md, pb, numberTag, notCellMask, c.destination, cfr, table, c.frame, c.callLinkInfo)\n'
            % (t, t))


# The enumerator opcodes whose fast path calls a Swift cold path (enumeratorNextColdW, enumeratorPutMegamorphicW): the
# handler leaves it out (cold: false, .slow where it was called) and the .slow tail runs the whole thing (cold: true;
# the fast checks again, their only side effect an idempotent metadata or), then the C slow path.
ENUM_COLD = ('enumerator_next', 'enumerator_put_by_val')


def enum_cold_tail(op, w, W):
    rare = 'llintBarrier12_' + tail_name(op, w) if op in BARRIER_TAILS else asm(w)
    return ('@_silgen_name("swift_llint_enum_cold_%s%s")\n@convention(preserve: "x19-x24,d8-d15")\n'
            '@inline(never)\nfunc llintEnumCold_%s(%s) {\n'
            '  switch %s {\n  case .done: break\n  case .slow: become %s(%s)\n  case .asm: become %s(%s)\n  }\n'
            '  let next = pc &+ %s.length(%d)\n%s\n}\n'
            % (op, sfx(w), tail_name(op, w), ARGS9, ENUM8[op].replace('%s.self', '%s.self, cold: true') % W,
               slow(w), PASS, rare, PASS, W, NOPS[op], DISPATCH_RELOAD))


def iter_open_slow(op, w, W):
    """iterator_open / async_iterator_open after their inline cases: the try-fast C call, then the generic call."""
    generic = ('asyncIteratorOpenGenericW(%s.self, pc, cfr, x23, md, pb)' % W if op == 'async_iterator_open' else
               'iteratorOpenGenericW(%s.self, pc, cfr, x23, md, pb, notCellMask)' % W)
    return ('@_silgen_name("swift_llint_iter_open_slow_%s%s")\n@convention(preserve: "x19-x24,d8-d15")\n'
            '@inline(never)\nfunc llintIterOpenSlow_%s(%s) {\n'
            '  guard let r = callModePath(%s_try_fast_%s, pc, cfr, pb) else { become llintThrow(%s) }\n'
            '  if r.mode != 1 {\n    let next = r.pc &+ %s.length(9)\n  %s\n  }\n'
            '  guard r.nonNull else { become llintThrow(%s) }\n'
            '  let c = %s\n%s}\n'
            % (op, sfx(w), tail_name(op, w), ARGS9, op, w or 'narrow', PASS, W, DISPATCH_RELOAD, PASS, generic,
               call_tail_become(op, w)))


def body8(op, kind, w, W):
    if kind == 'call8':
        oid, size, ap, ce, ac, av, mi = CALLS8[op]
        return ('  superConstructPrologueW(%s.self, pc, cfr, md, pb)\n'
                '  let c = setUpCallW(%s.self, pc, cfr, x23, md, pb, notCellMask, bounds, opcodeID: %d, metadataSize: %d,\n'
                '                     arrayProfile: %s, calleeAt: %d, argcAt: %d, argvAt: %d, metadataAt: %d)\n'
                % (W, W, oid, size, ap, ce, ac, av, mi) + call_tail_become(op, w))
    if kind == 'varargs':
        pro = ('  superConstructVarargsPrologueW(%s.self, pc, cfr, x23, md, pb, notCellMask)\n' % W
               if op == 'super_construct_varargs' else '')
        return pro + '  canaryTrap()\n  become llintVarargs_%s(%s)\n' % (tail_name(op, w), PASS)
    if kind == 'switchchar':
        return ('  guard let next = switchCharW(%s.self, pc, cfr, x23, x24, pb, notCellMask) else { become llintSlowDirect_SwitchChar(%s) }\n%s\n'
                % (W, PASS, DISPATCH))
    if kind == 'enum':
        rare = 'llintBarrier12_' + tail_name(op, w) if op in BARRIER_TAILS else asm(w)
        call, slowT = ENUM8[op] % W, slow(w)
        if op in ENUM_COLD:  # the handler without the Swift cold path, which its .slow tail tries first (enum_cold_tail)
            call, slowT = ENUM8[op].replace('%s.self', '%s.self, cold: false') % W, 'llintEnumCold_' + tail_name(op, w)
        return ('  switch %s {\n  case .done: break\n  case .slow: become %s(%s)\n  case .asm: become %s(%s)\n  }\n'
                '  let next = pc &+ %s.length(%d)\n%s\n') % (call, slowT, PASS, rare, PASS, W, NOPS[op], DISPATCH)
    t = tail_name(op, w)
    if kind == 'iteropen':  # the fast-array case inline, the C call and the generic call in a tail (extra8)
        return ('  if iteratorOpenFastArrayW(%s.self, pc, cfr, x23, md, pb, numberTag, notCellMask) {\n    let next = pc &+ %s.length(9)\n  %s\n  }\n'
                '  become llintIterOpenSlow_%s(%s)\n' % (W, W, DISPATCH, t, PASS))
    if kind == 'iternext':
        return ('  switch iteratorNextW(%s.self, pc, cfr, x23, md, pb, numberTag, notCellMask) {\n  case .done: break\n'
                '  case .tryFast: become iteratorNextTryFast%s(%s)\n  case .fastArray: become iteratorNextFastArray%s(%s)\n'
                '  case .fastString: become iteratorNextFastString%s(%s)\n  case .generic: become iteratorNextGeneric%s(%s)\n  }\n'
                '  let next = pc &+ %s.length(10)\n%s\n') % (W, t, PASS, t, PASS, t, PASS, t, PASS, W, DISPATCH)
    raise Exception(kind)


DIRECTSLOW8 = {'get_prototype_of': ('slow_path_get_prototype_of', 3), 'to_string': ('slow_path_to_string', 2),
               'to_object': ('slow_path_to_object', 4), 'to_number': ('slow_path_to_number', 3)}


def extra8():
    # The functions the slow-call handlers become besides each other: the varargs asm stubs (declared) and
    # their Swift links; iterator_next's cold C calls (one C call each, so the fast handler has no
    # frame record) and its generic call.
    out = []
    for w, W in ALLW:
        for op, (f, n) in DIRECTSLOW8.items():
            out.append('@_silgen_name("swift_llint_slow_direct_%s%s")\n@convention(preserve: "x19-x24,d8-d15")\n'
                       '@inline(never)\nfunc llintSlowDirect_%s(%s) {\n'
                       '  guard let p = callSlowPath(%s, pc, cfr, pb) else { become llintThrow(%s) }\n'
                       '  let next = p &+ %s.length(%d)\n%s\n}\n' % (op, sfx(w), tail_name(op, w), ARGS9, f, PASS, W, n, DISPATCH_RELOAD))
        for op, (oid, size, mi, _f, _c) in VARARGS8.items():
            t = tail_name(op, w)
            out.append(varargs_pieces('op_%s%s' % (op, sfx(w)), t, VARARGS8[op][3], VARARGS8[op][4]))
            out.append('// x24 = the callee frame (SwiftLLIntShims.s SWIFT_VARARGS).\n'
                       '@_silgen_name("swift_llint_varargs_link_op_%s%s")\n@convention(preserve: "x19-x24,d8-d15")\n'
                       'func opVarargsLink%s(%s) {\n'
                       '  let c = varargsLinkW(%s.self, pc, cfr, x23, x24, md, pb, opcodeID: %d, metadataSize: %d, metadataAt: %d)\n%s}\n'
                       % (op, sfx(w), t, ARGS9.replace('UnlinkedCodeBlockView', 'CalleeFrameView'), W, oid, size, mi, call_tail_become(op, w)))
        for op in ENUM_COLD:
            out.append(enum_cold_tail(op, w, W))
        out.append(iter_open_slow('iterator_open', w, W))
        t = tail_name('iterator_next', w)
        for nm, cf in (('TryFast', 'try_fast'), ('FastArray', 'fast_array'), ('FastString', 'fast_string')):
            gen = '  if r.mode == 1 { become iteratorNextGeneric%s(%s) }\n' % (t, PASS) if nm == 'TryFast' else ''
            out.append('@_silgen_name("swift_llint_iterator_next_%s%s")\n@convention(preserve: "x19-x24,d8-d15")\n'
                       '@inline(never)\nfunc iteratorNext%s%s(%s) {\n'
                       '  guard let r = callModePath(iterator_next_%s_%s, pc, cfr, pb) else { become llintThrow(%s) }\n%s'
                       '  let next = r.pc &+ %s.length(10)\n%s\n}\n'
                       % (cf, sfx(w), nm, t, ARGS9, cf, w or 'narrow', PASS, gen, W, DISPATCH_RELOAD))
        out.append('@_silgen_name("swift_llint_iterator_next_generic%s")\n@convention(preserve: "x19-x24,d8-d15")\n'
                   '@inline(never)\nfunc iteratorNextGeneric%s(%s) {\n'
                   '  let c = iteratorNextGenericW(%s.self, pc, cfr, x23, md, pb)\n%s}\n'
                   % (sfx(w), t, ARGS9, W, call_tail_become('iterator_next', w)))
    return out


def call_sites():
    return ([(op, w) for op, k in OPS_GENERIC + WIDE_FORMS_OF_HAND_HANDLERS if k == 'call' for w, _ in (ALLW if (op, k) in OPS_GENERIC else WIDTHS)]
            + [(op, w) for op, k in OPS_VALUE_ITER_EXTRA if k in ('call8', 'varargs', 'iteropen', 'iternext') for w, _ in ALLW]
            + [(op, w) for op, k in OPS_CALLS_ITERATORS if k in ('asynciteropen', 'asynciternext') for w, _ in ALLW])


# narrow op_call_varargs / op_construct_varargs / op_super_construct_varargs from a DirectArguments, an Int32 /
# Contiguous JSArray or a JSCellButterfly, and op_call_varargs_with_spread whose spreads are Contiguous, skip both C
# calls (interpreter/VarargsAndConstruct.swift): the frame function, the fill function and the CallLinkInfo's offset in
# the opcode's metadata.
FAST_VARARGS_OPS = {'op_call_varargs': ('varargsFastFrame', 'varargsFastFill', 'LLINT_OP_CALL_VARARGS_CALL_LINK_INFO'),
                    'op_construct_varargs': ('varargsFastFrame', 'varargsFastFill', 'LLINT_OP_CONSTRUCT_VARARGS_CALL_LINK_INFO'),
                    'op_super_construct_varargs': ('varargsFastFrame', 'varargsFastFill',
                                                   'LLINT_OP_SUPER_CONSTRUCT_VARARGS_CALL_LINK_INFO'),
                    'op_call_varargs_with_spread': ('varargsWithSpreadFrame', 'varargsWithSpreadFill',
                                                    'LLINT_OP_CALL_VARARGS_WITH_SPREAD_CALL_LINK_INFO')}


def fast_varargs(name, t):
    return ('#if !LLINT_NO_FAST_VARARGS\n'
            '  if let frame = %s(pc, cfr, x23, pb, notCellMask) {\n'
            '    become llintVarargsFast_%s(md, pb, numberTag, notCellMask, pc, cfr, table, x23, frame)\n'
            '  }\n'
            '#endif\n') % (FAST_VARARGS_OPS[name][0], t)


def fast_varargs_piece(name, t):
    oid, size, _mi, _f, _c = VARARGS8[name[3:]]
    sp_args = ARGS9.replace('UnlinkedCodeBlockView', 'StackPointerWord')
    return ('@_silgen_name("swift_llint_varargs_fast_%s")\n@convention(preserve: "x19-x24,d8-d15")\n'
            '@_semantics("experimental.fp_lr_are_data")\n@inline(never)\n'
            'func llintVarargsFast_%s(%s) {\n'
            '  let frame = x24\n'
            '  %s%s(pc, cfr, x23, md, pb, notCellMask, frame: frame, opcodeID: %d, metadataSize: %d, callLinkInfo: %s)\n'
            '  let callee = frame.calleeFrame\n'
            '  callee.setSPForCall()\n'
            '  become opVarargsLink%s(md, pb, numberTag, notCellMask, pc, cfr, table, x23, callee)\n}\n'
            % (name, t, sp_args, 'unsafe ' if FAST_VARARGS_OPS[name][1] == 'varargsWithSpreadFill' else '', FAST_VARARGS_OPS[name][1], oid, size, FAST_VARARGS_OPS[name][2], t))


def varargs_pieces(name, t, frame_fn, call_fn):
    """SwiftLLIntShims.s SWIFT_VARARGS in Swift (doCallVarargs): the frame-size C call and its checks (ordinary
    function), sp = the frame it returned and the call-site index stored (frameless), the varargs C call and its checks
    (ordinary, its frame below that sp), sp = the callee frame + 16 and x24 = the callee frame (frameless), then the
    call-link work (swift_llint_varargs_link_<name>)."""
    sp_args = ARGS9.replace('UnlinkedCodeBlockView', 'StackPointerWord')
    return ('@_silgen_name("swift_llint_varargs_%s")\n@convention(preserve: "x19-x24,d8-d15")\n@inline(never)\n'
            'func llintVarargs_%s(%s) {\n'
            '%s'
            '  let r = varargsSlowCall(%s, pc, cfr, pb, signalOnZero: false)\n'
            '  guard let sp = r.sp else { become llintThrow(md, pb, numberTag, notCellMask, r.pc, cfr, table, x23, x24) }\n'
            '  become llintVarargsFrame_%s(md, pb, numberTag, notCellMask, r.pc, cfr, table, x23, sp)\n}\n'
            '@_silgen_name("swift_llint_varargs_frame_%s")\n@convention(preserve: "x19-x24,d8-d15")\n'
            '@_semantics("experimental.fp_lr_are_data")\n@inline(never)\n'
            'func llintVarargsFrame_%s(%s) {\n'
            '  varargsSetFrame(pc, cfr, x24)\n'
            '  become llintVarargsCall_%s(%s)\n}\n'
            '@_silgen_name("swift_llint_varargs_call_%s")\n@convention(preserve: "x19-x24,d8-d15")\n@inline(never)\n'
            'func llintVarargsCall_%s(%s) {\n'
            '  let r = varargsSlowCall(%s, pc, cfr, pb, signalOnZero: true)\n'
            '  guard let sp = r.sp else { become llintThrow(md, pb, numberTag, notCellMask, r.pc, cfr, table, x23, x23.unlinked) }\n'
            '  become llintVarargsCallee_%s(md, pb, numberTag, notCellMask, r.pc, cfr, table, x23, sp)\n}\n'
            '@_silgen_name("swift_llint_varargs_callee_%s")\n@convention(preserve: "x19-x24,d8-d15")\n'
            '@_semantics("experimental.fp_lr_are_data")\n@inline(never)\n'
            'func llintVarargsCallee_%s(%s) {\n'
            '  let callee = varargsCalleeSP(x24)\n'
            '  become %s(md, pb, numberTag, notCellMask, pc, cfr, table, x23, callee)\n}\n'
            % (name, t, ARGS9, fast_varargs(name, t) if name in FAST_VARARGS_OPS else '', frame_fn, t,
               name, t, sp_args, t, PASS,
               name, t, sp_args, call_fn, t,
               name, t, sp_args, 'opVarargsLink' + t)) + (fast_varargs_piece(name, t) if name in FAST_VARARGS_OPS else '')


def call_tails():
    out = []
    targs = ('_ md: MetadataTable, _ pb: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,\n'
             '    _ destination: CodeAddress, _ cfr: CallFrame, _ table: DispatchTable, _ calleeFrame: CalleeFrameView, _ callLinkInfo: CallLinkInfoView')
    for op, w in call_sites():
        t = camel(op) + camel(w) if w else camel(op)
        # The call tails are Swift (they were SwiftLLIntShims.s SWIFT_CALL_TAIL / SWIFT_CALL_TAIL_LINKINFO): the
        # registers the asm's call leaves, sp = the callee frame + 16, then the call itself:
        # LLIntRegs.callReturningTo (`blr x5; b swift_llint_retentry_<name>`).
        for kind, nm, helper, regs in (('', 'llintCallTail7_', 'callTailMonomorphicTarget', 't.callee, t.callee, t.codeBlock'),
                                       ('linkinfo_', 'llintCallTailLinkInfo7_', 'callTailLinkInfoTarget', 't.callee, t.linked, callLinkInfo.raw')):
            out.append('@_silgen_name("swift_llint_call_tail_%sop_%s%s")\n@convention(preserve: "x19-x24,d8-d15")\n'
                       '@_semantics("experimental.fp_lr_are_data")\n@inline(never)\n'
                       'func %s%s(%s) {\n'
                       '  let t = %s(calleeFrame%s)\n'
                       '  LLIntRegs.callReturningTo(destination, llintRetentry_%s, md, pb, numberTag, notCellMask, %s)\n}\n'
                       % (kind, op, sfx(w), nm, t, targs, helper, ', callLinkInfo' if kind else '', t, regs))
    return out

def camel(op):
    return ''.join(p.capitalize() for p in op.split('_'))

def jump_tail(slow):
    return ('  guard let t = o else { become %s(%s) }\n'
            '  guard let next = t else { become llintJumpOutOfLine(%s) }\n%s\n') % (slow, PASS, PASS, DISPATCH)

def body(op, kind, w, W):
    if kind == 'compare':
        c, neg = COMPARE[op]
        return ('  let o = compareJumpW(%s.self, %s, negated: %s, pc, cfr, x23, pb, numberTag, bounds)\n' % (W, c, neg)
                + jump_tail('llintSlowBranch_' + op))
    if kind == 'truth':
        return ('  let o = truthJumpW(%s.self, jumpIf: %s, pc, cfr, x23, pb, numberTag, notCellMask, bounds)\n'
                % (W, 'true' if op == 'jtrue' else 'false') + jump_tail('llintSlowBranch_' + op))
    if kind == 'eq':
        return ('  let o = eqJumpW(%s.self, jumpIfEqual: %s, pc, cfr, x23, pb, numberTag, notCellMask, bounds)\n'
                % (W, 'true' if op == 'jeq' else 'false') + jump_tail('llintSlowBranch_' + op))
    if kind == 'stricteq':
        return ('  let o = strictEqJumpW(%s.self, jumpIfEqual: %s, pc, cfr, x23, pb, numberTag, notCellMask, bounds)\n'
                % (W, 'true' if op == 'jstricteq' else 'false') + jump_tail('llintSlowBranch_' + op))
    if kind == 'jmp':
        return ('  canaryTrap()\n  let bs = pb.stream(x24)\n'
                '  guard let next = jumpTargetW(%s.self, true, k: 1, operands: 1, pc, bs) else {\n'
                '    become llintJumpOutOfLine(%s)\n  }\n  become table[bs.u8(next)](%s)\n') % (W, PASS, NEXT)
    if kind == 'slowcall':  # the asm handler is only its C slow path (the interpreter/ handler files); called directly
        return body7(op, 'slowcall7', w, W)
    if kind == 'slowjump':
        return ('  let _ = bounds\n  canaryTrap()\n  guard let next = callSlowPath(llint_slow_path_switch_string, pc, cfr, pb) else { become llintThrow(%s) }\n%s\n'
                % (PASS, DISPATCH_RELOAD))
    if kind == 'mov':
        return '  movW(%s.self, pc, cfr, x23, pb, numberTag, bounds)\n  let next = pc &+ %s.length(2)\n%s\n' % (W, W, DISPATCH)
    BITS = {'bitand': ('and', 5), 'bitor': ('or', 5), 'bitxor': ('xor', 5), 'lshift': ('shl', 4), 'rshift': ('sar', 4),
            'urshift': ('shr', 3)}
    if kind == 'bitop':  # a slow tail per op and width (bitop_tail), not the shared llintSlow<W>
        k, n = BITS[op]
        return ('  guard _fastPath(bitBinaryW(%s.self, .%s, pc, cfr, x23, pb, numberTag, bounds)) else { become llintSlowDirect_%s%s(%s) }\n'
                '  let next = pc &+ %s.length(%d)\n%s\n') % (W, k, camel(op), camel(w), PASS, W, n, DISPATCH)
    fast = {'arith': 'binaryArithW(%s.self, .%s, pc, cfr, x23, x24, pb, numberTag, bounds)' % (W, op),
            'getbyid': 'getByIdW(%s.self, pc, cfr, x23, md, pb, numberTag, notCellMask, bounds)' % W,
            'getbyval': 'getByValW(%s.self, pc, cfr, x23, md, pb, numberTag, notCellMask, bounds)' % W,
            'putbyid': 'putByIdW(%s.self, pc, cfr, x23, md, pb, numberTag, notCellMask, bounds)' % W,
            'resolvescope': 'resolveScopeW(%s.self, pc, cfr, md, pb)' % W,
            'getfromscope': 'getFromScopeW(%s.self, pc, cfr, md, pb, numberTag)' % W}
    operands = {'arith': 5, 'getbyid': 5, 'getbyval': 5, 'putbyid': 5, 'resolvescope': 6, 'getfromscope': 8}
    rare = {'arith': 'llintSlow' + camel(w), 'getbyid': 'llintGetByIdRare' + camel(w), 'getbyval': 'llintSlow' + camel(w),
            'putbyid': 'llintPutByIdRare' + camel(w), 'resolvescope': 'llintResolveScopeRare' + camel(w),
            'getfromscope': 'llintGetFromScopeRare' + camel(w)}
    if kind == 'ret':
        return ('  guard let value = retW(%s.self, pc, cfr, x23, x24, pb, numberTag, bounds) else { become llintRetReplace%s(%s) }\n'
                '  become llintRetTail(md, pb, numberTag, notCellMask, pc, cfr, table, value, x24)\n') % (W, camel(w), PASS)
    return ('  guard _fastPath(%s) else { become %s(%s) }\n  let next = pc &+ %s.length(%d)\n%s\n'
            % (fast[kind], rare[kind], PASS, W, operands[kind], DISPATCH))

# The slow tail of a wide bit op, placed right after its handler (as the narrow ones are): two
# numbers in Swift (bitNumberW: ToInt32 of a double operand, the profile write), else its own C slow path called
# directly, dispatching from its own br.
BITTAIL = {'bitand': ('and', 'true', 5), 'bitor': ('or', 'true', 5), 'bitxor': ('xor', 'true', 5),
           'lshift': ('shl', 'true', 4), 'rshift': ('sar', 'true', 4), 'urshift': ('shr', 'false', 3)}

def bitop_tail(op, w, W):
    k, prof, n = BITTAIL[op]
    return ('@_silgen_name("swift_llint_slow_direct_%s_%s")\n@convention(preserve: "x19-x24,d8-d15")\n@inline(never)\n'
            'func llintSlowDirect_%s%s(%s) {\n'
            '  if bitNumberW(%s.self, .%s, profiled: %s, shadow: slow_path_%s, pc, cfr, x23, x24, pb, numberTag) {\n'
            '    let next = pc &+ %s.length(%d)\n  %s\n  }\n'
            '  guard let p = callSlowPath(slow_path_%s, pc, cfr, pb) else { become llintThrow(%s) }\n'
            '  let next = p &+ %s.length(%d)\n%s\n}\n') % (op, w, camel(op), camel(w), ARGS9, W, k, prof, op, W, n, DISPATCH_RELOAD,
                                                      op, PASS, W, n, DISPATCH_RELOAD)

out = ['// GENERATED by scripts/generate-entries.py from its opcode table; edit that, not this file.',
       '// The wide16/wide32 handler entry points; the logic is in the interpreter/ handler files',
       '// (the generic helpers named in each body).', '', 'import SwiftLLIntViews', '']
for w, W in WIDTHS:
    out.append('''// The C slow path of a %(w)s value instruction (slowPathWide), else the asm.
@_silgen_name("swift_llint_slow_%(w)s")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintSlow%(C)s(%(A)s) {
  guard let (f, n) = slowPathWide(pb.stream(x24).u8(pc &+ 1)) else { become llintAsm%(C)s(%(P)s) }
  guard let p = callSlowPath(f, pc, cfr, pb) else { become llintThrow(%(P)s) }
  let next = p &+ %(W)s.length(n)
%(D)s
}

// op_get_by_id at %(w)s: shared Baseline JIT HandlerIC when enabled, else C slow path.
@_silgen_name("swift_llint_call_tail_ic_op_get_by_id_%(w)s")
@convention(preserve: "x19-x24,d8-d15")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func llintGetByIdICCall%(C)s(_ md: MetadataTable, _ jitData: BytecodePtr, _ numberTag: UInt64, _ notCellMask: NotCellMask,
    _ base: UInt, _ propertyCache: HandlerPropertyICView, _ cfr: CallFrame, _ pc: UInt, _ handler: InlineCacheHandlerView) {
  cfr.storeCallSiteIndex(pc)
  LLIntRegs.resetStackPointer(cfr, cfr.codeBlockView)
  unsafe LLIntRegs.callICReturningTo(handler.callTarget, llintRetentry_GetByIdIC%(C)s,
      md, jitData, numberTag, notCellMask, base, propertyCache.raw, 0, 0, 0, handler.raw)
}

@_silgen_name("swift_llint_get_by_id_rare_%(w)s")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintGetByIdRare%(C)s(%(A)s) {
  if swift_llint_use_handler_ic() {
    if let ic = prepareGetByIdHandlerICW(%(W)s.self, pc, cfr, x23, pb, notCellMask) {
      become llintGetByIdICCall%(C)s(md, ic.jitData, numberTag, notCellMask, ic.base, ic.propertyCache, cfr, pc, ic.handler)
    }
  }
  guard let p = callSlowPath(llint_slow_path_get_by_id, pc, cfr, pb) else { become llintThrow(%(P)s) }
  let next = p &+ %(W)s.length(5)
%(D)s
}

// op_put_by_id at %(w)s: everything but the barrier-free cached replace.
@_silgen_name("swift_llint_put_by_id_rare_%(w)s")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintPutByIdRare%(C)s(%(A)s) {
  if let next = putByIdRareW(%(W)s.self, pc, cfr, x23, md, pb, numberTag, notCellMask) {
  %(D)s
  }
  guard let p = callSlowPath(llint_slow_path_put_by_id, pc, cfr, pb) else { become llintThrow(%(P)s) }
  let next = p &+ %(W)s.length(5)
%(D)s
}
''' % dict(w=w, W=W, C=camel(w), A=ARGS9, P=PASS, D=DISPATCH_RELOAD))
    for op, kind in OPS:
        out.append('@_silgen_name("swift_llint_op_%s_%s")\n@convention(preserve: "x19-x24,d8-d15")\n'
                   'func op%s%s(%s) {\n%s}\n' % (op, w, camel(op), camel(w), ARGS, body(op, kind, w, W)))
        if kind == 'bitop':
            out.append(bitop_tail(op, w, W))
out.append('''// The C slow path of a narrow generated value instruction (slowPathWide's
// table), else the asm.
@_silgen_name("swift_llint_slow_narrow")
@convention(preserve: "x19-x24,d8-d15")
@inline(never)
func llintSlowNarrow(%(A)s) {
  guard let (f, n) = slowPathWide(pb.stream(x24).u8(pc)) else { become llintAsm(%(P)s) }
  guard let p = callSlowPath(f, pc, cfr, pb) else { become llintThrow(%(P)s) }
  let next = p &+ Narrow.length(n)
%(D)s
}
''' % dict(A=ARGS9, P=PASS, D=DISPATCH_RELOAD))
out += call_tails()
out += extra8()
for w, W in ALLW:
    for op, kind in OPS_GENERIC + OPS_VALUE_ITER + (WIDE_FORMS_OF_HAND_HANDLERS if w else []):
        out.append('@_silgen_name("swift_llint_op_%s%s")\n@convention(preserve: "x19-x24,d8-d15")\n'
                   'func op%s%s(%s) {\n%s}\n' % (op, sfx(w), camel(op), camel(w), ARGS, body7(op, kind, w, W)))
for w, W in ALLW:
    for op, kind in OPS_CALLS_ITERATORS:
        inln = '@inline(never)\n' if kind == 'directeval' else ''
        out.append('@_silgen_name("swift_llint_op_%s%s")\n@convention(preserve: "x19-x24,d8-d15")\n%s'
                   'func op%s%s(%s) {\n%s}\n' % (op, sfx(w), inln, camel(op), camel(w), ARGS, body7(op, kind, w, W)))
    out += extra11(w, W)
# Last, so nothing that existed before moves.
for w, W in ALLW:
    out += extra12(w, W)
out += SLOW_TAILS
open(os.path.join(GEN, 'HandlerWideEntries.swift'), 'w').write(mark_unsafe_calls(in_handler_section('\n'.join(out))))
inc = ['// GENERATED by scripts/generate-entries.py: the entry shims of the wide handlers (SwiftLLIntShims.s includes this).']
for w, _ in WIDTHS:
    for op, _k in OPS:
        inc.append('        SWIFT_ENTRY op_%s_%s' % (op, w))
for w, _ in ALLW:
    for op, _k in OPS_GENERIC + OPS_VALUE_ITER + (WIDE_FORMS_OF_HAND_HANDLERS if w else []):
        inc.append('        SWIFT_ENTRY op_%s%s' % (op, sfx(w)))
for w, _ in ALLW:
    pass  # the varargs calls (SWIFT_VARARGS) are Swift (varargs_pieces).
# The call tails (SWIFT_CALL_TAIL / _LINKINFO) are Swift (call_tails() above).
# Last, so no existing shim moves.
for w, _ in ALLW:
    for op, _k in OPS_CALLS_ITERATORS:
        inc.append('        SWIFT_ENTRY op_%s%s' % (op, sfx(w)))
write_if_changed(os.path.join(GEN, 'HandlerWideShims.inc'), '\n'.join(inc) + '\n')
_cxx('SWIFT_LLINT_OPCODES_WIDE', ' '.join('macro(op_%s)' % op for op, _ in OPS + OPS_GENERIC + WIDE_FORMS_OF_HAND_HANDLERS + OPS_VALUE_ITER + OPS_CALLS_ITERATORS))
_cxx('SWIFT_LLINT_OPCODES_P7', ' '.join('macro(op_%s)' % op for op, _ in OPS_GENERIC))
_cxx('SWIFT_LLINT_OPCODES_P8', ' '.join('macro(op_%s)' % op for op, _ in OPS_VALUE_ITER + OPS_CALLS_ITERATORS))

# ---------------------------------------------------------------------------
# interpreter/OpcodeCores.swift: the wide forms of the 18 narrow-only Swift opcodes, and the opcodes no width of which
# was in Swift, at all three widths. Written to generated/OpcodeWideEntries.swift / generated/OpcodeWideShims.inc (compiled and assembled after
# everything else, so nothing that existed before moves). Each entry: op -> (widths, kind, core, operand count,
# C slow path, barrier cell, rare tail). core: an expression of type OpcodeOutcome (kind 'value'), UInt? (kind 'jump': nil =
# out of line), or None. The C slow path / barrier cell / rare body are templates over the width type (%(W)s).
CORE_WIDE_ONLY = [w for w in WIDTHS]
CORE_ALL_WIDTHS = ALLW
PB13 = 'JSCellView(cell: f.operandW(%(W)s.self, bs, pc, 1))'
OPS_CORES = [
    # (a) the wide forms
    ('inc', CORE_WIDE_ONLY, 'value', 'incDecW(%(W)s.self, 1, pc, f, bs, x24, numberTag)', 2, 'slow_path_inc', None, None),
    ('dec', CORE_WIDE_ONLY, 'value', 'incDecW(%(W)s.self, -1, pc, f, bs, x24, numberTag)', 2, 'slow_path_dec', None, None),
    ('loop_hint', CORE_WIDE_ONLY, 'value', 'loopHintW(x24)', 0, None, None, 'loophint'),
    ('check_traps', CORE_WIDE_ONLY, 'value', 'checkTrapsW(x23)', 0, None, None, 'traps'),
    ('to_this', CORE_WIDE_ONLY, 'value', 'toThisW(%(W)s.self, pc, f, bs, md, notCellMask)', 4, 'slow_path_to_this', None, None),
    ('stricteq', CORE_WIDE_ONLY, 'value', 'strictEqW(%(W)s.self, negated: false, pc, f, bs, numberTag, notCellMask)', 3, 'slow_path_stricteq', None, None),
    ('nstricteq', CORE_WIDE_ONLY, 'value', 'strictEqW(%(W)s.self, negated: true, pc, f, bs, numberTag, notCellMask)', 3, 'slow_path_nstricteq', None, None),
    ('to_numeric', CORE_WIDE_ONLY, 'value', 'toNumericW(%(W)s.self, pc, f, bs, x24, numberTag)', 3, 'slow_path_to_numeric', None, None),
    ('div', CORE_WIDE_ONLY, 'value', 'divW(%(W)s.self, pc, f, bs, x24, numberTag)', 5, 'slow_path_div', None, None),
    ('mod', CORE_WIDE_ONLY, 'value', 'modW(%(W)s.self, pc, f, bs, numberTag)', 3, 'slow_path_mod', None, None),
    ('unsigned', CORE_WIDE_ONLY, 'value', 'unsignedW(%(W)s.self, pc, f, bs, numberTag)', 3, 'slow_path_unsigned', None, 'unsigned'),
    ('eq', CORE_WIDE_ONLY, 'value', 'eqW(%(W)s.self, negated: false, pc, f, bs, numberTag)', 3, 'slow_path_eq', None, None),
    ('neq', CORE_WIDE_ONLY, 'value', 'eqW(%(W)s.self, negated: true, pc, f, bs, numberTag)', 3, 'slow_path_neq', None, None),
    ('jundefined_or_null', CORE_WIDE_ONLY, 'jump', 'undefinedOrNullJumpW(%(W)s.self, negated: false, pc, f, bs)', 2, None, None, None),
    ('jnundefined_or_null', CORE_WIDE_ONLY, 'jump', 'undefinedOrNullJumpW(%(W)s.self, negated: true, pc, f, bs)', 2, None, None, None),
    ('get_length', CORE_WIDE_ONLY, 'value', 'getLengthW(%(W)s.self, pc, f, bs, md, numberTag, notCellMask)', 4, 'llint_slow_path_get_length', None, None),
    ('put_by_val', CORE_WIDE_ONLY, 'value', 'putByValW(%(W)s.self, direct: false, pc, f, bs, md, numberTag, notCellMask)', 5, 'llint_slow_path_put_by_val', PB13, None),
    ('put_to_scope', CORE_WIDE_ONLY, 'value', 'putToScopeW(%(W)s.self, pc, f, bs, x23, md, numberTag, notCellMask)', 7,
     'putToScopeCPathW(%(W)s.self, pc, bs, md)', 'putToScopeBarrierCellW(%(W)s.self, pc, f, bs, x23, md)', 'puttoscope'),
    # (b) the opcodes whose every width is a core
    ('below', CORE_ALL_WIDTHS, 'value', 'belowW(%(W)s.self, orEqual: false, pc, f, bs)', 3, None, None, None),
    ('beloweq', CORE_ALL_WIDTHS, 'value', 'belowW(%(W)s.self, orEqual: true, pc, f, bs)', 3, None, None, None),
    ('jbelow', CORE_ALL_WIDTHS, 'jump', 'jbelowW(%(W)s.self, orEqual: false, pc, f, bs)', 3, None, None, None),
    ('jbeloweq', CORE_ALL_WIDTHS, 'jump', 'jbelowW(%(W)s.self, orEqual: true, pc, f, bs)', 3, None, None, None),
    ('get_scope', CORE_ALL_WIDTHS, 'value', 'getScopeW(%(W)s.self, pc, cfr, f, bs)', 1, None, None, None),
    ('has_structure_with_flags', CORE_ALL_WIDTHS, 'value', 'hasStructureWithFlagsW(%(W)s.self, pc, f, bs)', 3, None, None, None),
    ('identity_with_profile', CORE_ALL_WIDTHS, 'value', 'OpcodeOutcome.done', 3, None, None, None),
    ('nop', CORE_ALL_WIDTHS, 'value', 'OpcodeOutcome.done', 0, None, None, None),
    ('to_property_key', CORE_ALL_WIDTHS, 'value', 'toPropertyKeyW(%(W)s.self, pc, f, bs, notCellMask)', 2, 'slow_path_to_property_key', None, None),
    ('pow', CORE_ALL_WIDTHS, 'value', 'powW(%(W)s.self, pc, f, bs, numberTag)', 3, 'slow_path_pow', None, None),
    ('debug', CORE_ALL_WIDTHS, 'value', 'debugW(x23)', 2, 'llint_slow_path_debug', None, None),
    ('super_sampler_begin', CORE_ALL_WIDTHS, 'value', 'superSamplerW(1)', 0, None, None, None),
    ('super_sampler_end', CORE_ALL_WIDTHS, 'value', 'superSamplerW(0 &- 1)', 0, None, None, None),
    ('profile_control_flow', CORE_ALL_WIDTHS, 'value', 'profileControlFlowW(%(W)s.self, pc, bs, md)', 2, None, None, None),
    ('profile_type', CORE_ALL_WIDTHS, 'value', 'profileTypeW(%(W)s.self, pc, f, bs, x23, md, notCellMask)', 6, 'slow_path_profile_type_clear_log', None, None),
    ('log_shadow_chicken_prologue', CORE_ALL_WIDTHS, 'value', 'shadowChickenW(%(W)s.self, tail: false, pc, cfr, f, bs, x23)', 1, 'llint_slow_path_log_shadow_chicken_prologue', None, None),
    ('log_shadow_chicken_tail', CORE_ALL_WIDTHS, 'value', 'shadowChickenW(%(W)s.self, tail: true, pc, cfr, f, bs, x23)', 2, 'llint_slow_path_log_shadow_chicken_tail', None, None),
    ('get_by_id_direct', CORE_ALL_WIDTHS, 'value', 'getByIdDirectW(%(W)s.self, pc, f, bs, md, numberTag, notCellMask)', 5, 'llint_slow_path_get_by_id_direct', None, None),
    ('get_private_name', CORE_ALL_WIDTHS, 'value', 'getPrivateNameW(%(W)s.self, pc, f, bs, md, numberTag, notCellMask)', 5, 'llint_slow_path_get_private_name', None, None),
    ('put_private_name', CORE_ALL_WIDTHS, 'value', 'putPrivateNameW(%(W)s.self, pc, f, bs, md, numberTag, notCellMask)', 5, 'llint_slow_path_put_private_name', PB13, None),
    ('set_private_brand', CORE_ALL_WIDTHS, 'value', 'setPrivateBrandW(%(W)s.self, pc, f, bs, md, notCellMask)', 3, 'llint_slow_path_set_private_brand', PB13, None),
    ('check_private_brand', CORE_ALL_WIDTHS, 'value', 'checkPrivateBrandW(%(W)s.self, pc, f, bs, md, notCellMask)', 3, 'llint_slow_path_check_private_brand', None, None),
    ('put_by_val_direct', CORE_ALL_WIDTHS, 'value', 'putByValW(%(W)s.self, direct: true, pc, f, bs, md, numberTag, notCellMask)', 5, 'llint_slow_path_put_by_val_direct', PB13, None),
    ('throw', CORE_ALL_WIDTHS, 'direct', None, 1, 'llint_slow_path_throw', None, None),
    ('throw_static_error', CORE_ALL_WIDTHS, 'direct', None, 2, 'slow_path_throw_static_error', None, None),
    ('unreachable', CORE_ALL_WIDTHS, 'direct', None, 0, 'slow_path_unreachable', None, None),
    ('resolve_scope_for_hoisting_func_decl_in_eval', CORE_ALL_WIDTHS, 'direct', None, 3, 'slow_path_resolve_scope_for_hoisting_func_decl_in_eval', None, None),
    ('yield', CORE_ALL_WIDTHS, 'trap', None, 2, None, None, None),
    ('create_generator_frame_environment', CORE_ALL_WIDTHS, 'trap', None, 4, None, None, None),
    # (c)
    ('catch', CORE_ALL_WIDTHS, 'catch', None, 3, None, None, None),
]


def with_views(b, reload_bounds=False):
    need_bs = bool(re.search(r'\bbs\b', b))
    need_f = bool(re.search(r'\bf\b', b))
    pre = '  let bounds = LLIntBounds(x23, x24)\n' if (reload_bounds and (need_bs or need_f or re.search(r'\bbounds\b', b))) else ''
    if need_bs:
        pre += '  let bs = pb.stream(bounds)\n'
    if need_f:
        pre += '  let f = cfr.open(x23, bounds)\n'
    return pre + b


def p13_fn(sil, name, body, inline_never=True, args=None):
    return ('@_silgen_name("%s")\n@convention(preserve: "x19-x24,d8-d15")\n%sfunc %s(%s) {\n%s}\n'
            % (sil, '@inline(never)\n' if inline_never else '', name, args or ARGS, body))


def call_site_entry(name, t):
    """The call site <name> (was SwiftLLIntShims.s SWIFT_CALLSITE: `blr x5`, then the Swift return entry), still in the
    opcode map's js_trampoline_<op> slot (LLIntSwiftReturnLocations.h). Entered as the asm's call instruction is: x5 = the
    destination, x0..x2 set, sp = the callee frame + 16."""
    return ('@_silgen_name("swift_llint_callsite_%s")\n@convention(preserve: "x19-x24,d8-d15")\n'
            '@_semantics("experimental.fp_lr_are_data")\n@inline(never)\n'
            'func llintCallSite_%s(%s,\n    _ x0: UInt, _ x1: UInt, _ x2: UInt, _ x3: UInt, _ x4: UInt, _ x5: CodeAddress) {\n'
            '  LLIntRegs.callReturningTo(x5, llintRetentry_%s, md, pb, numberTag, notCellMask, x0, x1, x2)\n}\n'
            % (name, t, ARGS4, t))


def p15_retentry(name, t):
    """The Swift return entry of call site / return point <name>: entered by the callee's ret (after the
    call site's blr x5) or through the opcode map's <op>_return_location, with the result in x0 (the fifth
    argument), cfr in x29 and the LLInt's x25..x28; x19..x24 and d8..d15 are preserved across handlers."""
    return ('@_silgen_name("swift_llint_retentry_%s")\n@convention(preserve: "x19-x24,d8-d15")\n'
            '@_semantics("experimental.fp_lr_are_data")\n@inline(never)\n'
            'func llintRetentry_%s(%s, _ result: UInt) {\n'
            '  let f = llintReturnFrame()\n'
            '  become llintRetloc_%s(md, pb, numberTag, notCellMask, result, f.cfr, f.table, f.codeBlock, f.x24, f.bounds)\n}\n'
            % (name, t, ARGS4, t))


def p13_dispatch_after(n, W, base='pc', reload_b=False):
    return '  let next = %s &+ %s.length(%d)\n%s\n' % (base, W, n, DISPATCH_RELOAD if reload_b else DISPATCH)


def p13_entries(op, kind, core, n, slowf, barrier, rare, w, W):
    out = []
    t = tail_name(op, w)
    d = dict(W=W)
    slowT, barT, rareT = 'llintSlow13_' + t, 'llintBarrier13_' + t, 'llintRare13_' + t
    dead = 'swift_llint_not_supported()'
    direct_tail = None
    def tail_or_dead(present, name):
        return 'become %s(%s)' % (name, PASS) if present else dead
    if kind == 'value':
        check_stmt = ('' if core == 'OpcodeOutcome.done' else
                      '  switch %s {\n  case .done: break\n  case .slow: %s\n  case .barrier: %s\n  case .rare: %s\n  }\n'
                      % (core % d, tail_or_dead(slowf, slowT), tail_or_dead(barrier, barT), tail_or_dead(rare, rareT)))
        body = with_views(check_stmt + p13_dispatch_after(n, W))
    elif kind == 'jump':
        body = with_views('  guard let next = %s else { become llintJumpOutOfLine(%s) }\n%s\n' % (core % d, PASS, DISPATCH))
    elif kind == 'direct' and op not in OUTSIDE_HANDLER_SECTION:  # the C call in a cold tail (slow_tail)
        body = '  let _ = bounds\n  become llintSlowDirect_%s(%s)\n' % (t, PASS)
        direct_tail = slow_tail(op, w, W, slowf % d, n)
    elif kind == 'direct':
        body = ('  guard let p = callSlowPath(%s, pc, cfr, pb) else { become llintThrow(%s) }\n' % (slowf % d, PASS)
                + p13_dispatch_after(n, W, 'p', reload_b=True))
    elif kind == 'trap':
        body = '  %s\n' % dead
    elif kind == 'catch':  # two C calls: the whole body in a tail
        body = '  let _ = bounds\n  become llintCatchSlow_%s(%s)\n' % (t, PASS)
        direct_tail = p13_fn('swift_llint_catch_slow%s' % sfx(w), 'llintCatchSlow_' + t,
                             '  guard let next = catchW(%s.self, pc, cfr, x23, x24, pb) else { become llintThrow(%s) }\n%s\n'
                             % (W, PASS, DISPATCH_RELOAD), args=ARGS9)
    else:
        raise Exception(kind)
    out.append(p13_fn('swift_llint_op_%s%s' % (op, sfx(w)), 'op%s%s' % (camel(op), camel(w)), body, inline_never=(kind == 'trap')))
    if direct_tail:
        out.append(direct_tail)
    if kind == 'value' and slowf:
        out.append(p13_fn('swift_llint_slow13_%s%s' % (op, sfx(w)), slowT,
                          with_views('  guard let p = callSlowPath(%s, pc, cfr, pb) else { become llintThrow(%s) }\n' % (slowf % d, PASS), reload_bounds=True)
                          + p13_dispatch_after(n, W, 'p', reload_b=True), args=ARGS9))
    if barrier and not w and barrier == PB13 and n == 5:
        # Narrow, base at +1, length 6: exactly llintPutByIdBarrier, which LLVM would otherwise merge INTO this one
        # (turning the existing function into a branch here); reuse it instead.
        out[0] = out[0].replace('become %s(' % barT, 'become llintPutByIdBarrier(')
    elif barrier:
        out.append(p13_fn('swift_llint_barrier13_%s%s' % (op, sfx(w)), barT,
                          with_views('  %scfr.writeBarrier(%s)\n' % ('unsafe ' if 'JSCellView(cell:' in barrier else '', barrier % d), reload_bounds=True) + p13_dispatch_after(n, W, reload_b=True), args=ARGS9))
    if rare == 'loophint':
        rb = ('  if let t = loopOSRW(pc, cfr, x24, pb) {\n'
              '    become llintEnterJITAtLoop(md, pb, numberTag, notCellMask, t.target, cfr, table, x23, t.sp)\n  }\n'
              + p13_dispatch_after(n, W, reload_b=True))
    elif rare == 'traps':
        rb = ('  storeCallSiteIndex(cfr, pc)\n  let r = llint_slow_path_handle_traps(cfr.cPtr, pb.cPtr(at: pc))\n'
              '  if r.first != 0 { become llintThrow(%s) }\n' % PASS + p13_dispatch_after(n, W, reload_b=True))
    elif rare == 'unsigned':
        rb = with_views('  if unsignedRareW(%s.self, pc, f, bs, x24, numberTag) {\n  ' % W + p13_dispatch_after(n, W) + '  }\n'
                        '  become %s(%s)\n' % (slowT, PASS), reload_bounds=True)
    elif rare == 'puttoscope':
        rb = with_views('  if putToScopeRareW(%s.self, pc, cfr, f, bs, x23, md, numberTag, notCellMask) {\n  ' % W
                        + p13_dispatch_after(n, W, reload_b=True) + '  }\n  become %s(%s)\n' % (slowT, PASS), reload_bounds=True)
    elif rare is None:
        rb = None
    else:
        raise Exception(rare)
    if rb:
        out.append(p13_fn('swift_llint_rare13_%s%s' % (op, sfx(w)), rareT, rb, args=ARGS9))
    return out


opcode_wide = ['// GENERATED by scripts/generate-entries.py from interpreter/OpcodeCores.swift\'s cores; edit those, not this file.', '', 'import SwiftLLIntViews', '']
opcode_wide_inc = ['// GENERATED by scripts/generate-entries.py: the entry shims of the width-generic opcode cores (SwiftLLIntShims.s includes this).']
for op, widths, kind, core, n, slowf, barrier, rare in OPS_CORES:
    for w, W in widths:
        opcode_wide += p13_entries(op, kind, core, n, slowf, barrier, rare, w, W)
        # op_catch's entry (was SWIFT_CATCH_ENTRY) is Swift (the frame files (interpreter/Frames.swift and siblings) llintCatchEntry*).
        if kind != 'catch':
            opcode_wide_inc.append('        SWIFT_ENTRY op_%s%s' % (op, sfx(w)))
# The prefixes: their Swift handlers (interpreter/OperandWidths.swift opWide16 / opWide32) get entry shims too, so the live map's
# op_wide16 / op_wide32 (what the asm glue -- return locations, OSR exit return points, prologues -- dispatches a
# wide instruction through) is Swift and the asm prefixes can be compiled out as well.
CORE_PREFIXES = ['wide16', 'wide32']
for op in CORE_PREFIXES:
    opcode_wide_inc.append('        SWIFT_ENTRY op_%s' % op)
open(os.path.join(GEN, 'OpcodeWideEntries.swift'), 'w').write(mark_unsafe_calls(in_handler_section('\n'.join(opcode_wide))))
write_if_changed(os.path.join(GEN, 'OpcodeWideShims.inc'), '\n'.join(opcode_wide_inc) + '\n')
_cxx('SWIFT_LLINT_OPCODES_P13', ' '.join('macro(op_%s)' % op for op in [o for o, widths, *_ in OPS_CORES if widths is CORE_ALL_WIDTHS] + CORE_PREFIXES))
_cxx('SWIFT_LLINT_OPCODES_WIDE_P13', ' '.join('macro(op_%s)' % op for op, *_ in OPS_CORES))
# ---------------------------------------------------------------------------
# Swift return locations for the plain call opcodes (interpreter/ReturnLocations.swift has the why). Each Swift call tail of
# these opcodes used to jump to the asm's call instruction (_js_trampoline_<op>: blr x5) so the callee returned to
# the asm _<op>_return_location (sp reset, PC reload, store, value profile, dispatch through the live map into the
# next opcode's entry shim). Now it jumps to a SwiftLLIntShims.s call site (generated/ReturnLocationShims.inc SWIFT_CALLSITE: the same blr x5, then
# the sp reset and the Swift entry registers, with the result in x20) and a Swift function does the rest. The asm
# return locations stay for frames DFG OSR exit reifies (they reach them through the opcode map). Names are the
# call-site names of call_sites() / SWIFT_LLINT_CALL_SITES_P7 (plus the narrow op_call / op_call_ignore_result).
# op -> (dst operand or None, value profile operand or None, operand count), narrow numbering (Bytecodes.h,
# checked against each asm return location: opcode_wide/run/co2 disassembly).
CALL_RETURN_LOCATIONS = {'call': (1, 5, 6), 'call_ignore_result': (None, None, 4), 'construct': (1, 5, 6), 'super_construct': (1, 5, 6),
         'call_varargs': (1, 7, 8), 'call_varargs_with_spread': (1, 8, 9), 'construct_varargs': (1, 7, 8),
         'super_construct_varargs': (1, 7, 8), 'call_direct_eval_slow': (1, 8, 9), 'async_iterator_next': (1, 7, 8)}
return_locations = ['// GENERATED by scripts/generate-entries.py: the Swift return locations of the call opcodes; see interpreter/ReturnLocations.swift.', '', 'import SwiftLLIntViews', '']
return_location_inc = ['// GENERATED by scripts/generate-entries.py: the call sites of the call opcodes (SwiftLLIntShims.s includes this).']
return_location_flags = ['// GENERATED by scripts/generate-entries.py: call-site names whose Swift call tail goes to a Swift call site, as',
            '// labels (LLVM MC\'s .ifdef is false for a .set symbol) in a section of their own; nothing refers to them.',
            '        .section __TEXT,__swift_p14flags']
for op, (dst, vp, n) in CALL_RETURN_LOCATIONS.items():
    for w, W in ALLW:
        name = 'op_%s%s' % (op, sfx(w))
        body = '  let result = UInt64(pc)  // the call site passes the callee\'s result in the pc slot\n'
        if op == 'call':  # -D LLINT_CALL_RESULT_CANARY: op_call's result + 2 (an int32 + 1), the check that these return locations are reached
            body = ('#if LLINT_CALL_RESULT_CANARY\n  let result = UInt64(pc) &+ 1\n#else\n' + body + '#endif\n')
        body += '  let pc = callSiteBytecodeOffset(cfr)\n'
        if dst:
            body += '  let bs = pb.stream(x24)\n  let f = cfr.open(x23)\n'
            body += '  f.storeW(%s.self, bs, pc, %d, result)\n' % (W, dst)
            body += '  md.profileValue(%s.uns(bs, pc, %d), result)\n' % (W, vp)
        else:
            body += '  _ = result\n'
        body += '  let next = pc &+ %s.length(%d)\n%s\n' % (W, n, DISPATCH)
        return_locations.append(p13_fn('swift_llint_retloc_%s' % name, 'llintRetloc_%s' % tail_name(op, w), body, inline_never=False))
        return_locations.append(p15_retentry(name, tail_name(op, w)))
        return_locations.append(call_site_entry(name, tail_name(op, w)))
        return_location_flags.append('Lp14_%s:' % name)
# The getter / setter OSR-exit return points. DFG OSR exit reifies an LLInt frame whose instruction called a
# getter or setter (an inlined accessor of get_by_id, put_by_val, ...) and gives it the map's <op>_return_location as
# its return PC; nothing else returns there. Same frame half and Swift function as 14a, without the call site
# (SWIFT_RETENTRY). op -> (dst or None, value profile or None, operand count), checked against each asm return point
# (opcode_wide/run/co6 disassembly: profile-then-store for the gets, store only for the ins, dispatch only for the puts).
OSR14 = {'get_by_id': (1, 4, 5), 'get_by_val': (1, 4, 5), 'get_length': (1, 3, 4), 'get_by_id_direct': (1, 4, 5),
         'enumerator_get_by_val': (1, 7, 8), 'in_by_val': (1, None, 4), 'in_by_id': (1, None, 3),
         'enumerator_in_by_val': (1, None, 7), 'put_by_id': (None, None, 5), 'put_by_val': (None, None, 5),
         'put_by_val_direct': (None, None, 5), 'enumerator_put_by_val': (None, None, 8)}
for op, (dst, vp, n) in OSR14.items():
    for w, W in ALLW:
        name = 'op_%s%s' % (op, sfx(w))
        body = '  let result = UInt64(pc)  // the return entry passes the accessor\'s result in the pc slot\n'
        body += '  let pc = callSiteBytecodeOffset(cfr)\n'
        if vp or dst:
            body += '  let bs = pb.stream(bounds)\n'
        if vp:
            body += '  md.profileValue(%s.uns(bs, pc, %d), result)\n' % (W, vp)
        if dst:
            body += '  let f = cfr.open(x23)\n  f.storeW(%s.self, bs, pc, %d, result)\n' % (W, dst)
        if not dst:
            body += '  _ = result\n'
        body += '  let next = pc &+ %s.length(%d)\n%s\n' % (W, n, DISPATCH)
        return_locations.append(p13_fn('swift_llint_retloc_%s' % name, 'llintRetloc_%s' % tail_name(op, w), body, inline_never=False))
        return_locations.append(p15_retentry(name, tail_name(op, w)))
        if op == 'get_by_id':
            return_locations.append('''@_silgen_name("swift_llint_retentry_op_get_by_id_ic%s")
@convention(preserve: "x19-x24,d8-d15")
@_semantics("experimental.fp_lr_are_data")
@inline(never)
func llintRetentry_GetByIdIC%s(%s, _ result: UInt) {
  let f = llintReturnFrame()
  let pb = f.codeBlock.instructions
  become llintRetloc_%s(md, pb, numberTag, notCellMask, result, f.cfr, f.table, f.codeBlock, f.x24, f.bounds)
}
''' % (sfx(w), camel(w), ARGS4.replace('_ pb: BytecodePtr', '_ jitData: BytecodePtr'), tail_name(op, w)))
        return_location_inc.append('        SWIFT_RETENTRY %s' % name)
# The iterator opcodes' return locations (their call sites as the call opcodes'; the asm continued the instruction
# after the call, so the Swift return functions do too: interpreter/ReturnLocations.swift).
ITER14 = {'iterator_open': ('open', 6, 120, 'llint_slow_path_iterator_open_get_next', 9),
          'async_iterator_open': ('open', 7, 104, 'llint_slow_path_async_iterator_open_get_next', 9),
          'iterator_next': ('next', 3, 136, None, 10)}
for op, (kind, oid, size, getnext, n) in ITER14.items():
    for w, W in ALLW:
        name = 'op_%s%s' % (op, sfx(w)); t = tail_name(op, w)
        body = '  let result = UInt64(pc)  // the call site passes the callee\'s result in the pc slot\n'
        body += '  let pc = callSiteBytecodeOffset(cfr)\n'
        if kind == 'open':
            body += '  let bs = pb.stream(x24)\n  let f = cfr.open(x23)\n'
            body += '  f.storeW(%s.self, bs, pc, 1, result)\n  md.profileValue(%s.uns(bs, pc, 7), result)\n' % (W, W)
            body += ('  guard iteratorOpenGetNextW(%s.self, opcodeID: %d, metadataSize: %d, pc, f, bs, md, numberTag, notCellMask) else {\n'
                     '    become llintSlow14_%s(%s)\n  }\n' % (W, oid, size, t, PASS))
            return_locations.append(p13_fn('swift_llint_retloc_%s' % name, 'llintRetloc_%s' % t, body + p13_dispatch_after(n, W), inline_never=False))
            return_locations.append(p15_retentry(name, t))
            return_locations.append(p13_fn('swift_llint_slow14_%s' % name, 'llintSlow14_%s' % t,
                              '  guard let p = callSlowPath(%s, pc, cfr, pb) else { become llintThrow(%s) }\n' % (getnext, PASS)
                              + p13_dispatch_after(n, W, 'p', reload_b=True), args=ARGS9))
        else:
            body += '  let bs = pb.stream(x24)\n  let f = cfr.open(x23)\n'
            body += '  f.storeW(%s.self, bs, pc, 2, result)\n  md.profileValue(%s.uns(bs, pc, 7), result)\n' % (W, W)
            body += ('  switch iteratorNextGetDoneW(%s.self, pc, f, bs, md, numberTag, notCellMask) {\n  case .dispatch: break\n'
                     '  case .doneSlow: become llintIterNextDoneSlow14_%s(%s)\n  case .valueSlow: become llintIterNextValueSlow14_%s(%s)\n  }\n'
                     % (W, t, PASS, t, PASS))
            return_locations.append(p13_fn('swift_llint_retloc_%s' % name, 'llintRetloc_%s' % t, body + p13_dispatch_after(n, W), inline_never=False))
            return_locations.append(p15_retentry(name, t))
            return_locations.append(p13_fn('swift_llint_iter_next_done_slow14_%s' % name, 'llintIterNextDoneSlow14_%s' % t,
                ('  let s = llint_slow_path_iterator_next_get_done(cfr.cPtr, pb.cPtr(at: pc))\n'
                 '  if _slowPath(s.exception == ~0) { become llintThrow(%s) }\n'
                 '  let p = pb.offset(of: s.pc)\n'
                 '  if _slowPath(vmExceptionPending(x23)) { become llintThrow(%s) }\n'
                 '  let bounds = LLIntBounds(x23, x24)\n  let bs = pb.stream(bounds)\n  let f = cfr.open(x23, bounds)\n'
                 '  if iteratorNextAfterDoneW(%s.self, f.read(%s.reg(bs, p, 1)), p, f, bs, md, numberTag) == .valueSlow {\n'
                 '    become llintIterNextValueSlow14_%s(md, pb, numberTag, notCellMask, p, cfr, table, x23, x24)\n  }\n'
                 % (PASS, PASS, W, W, t)) + p13_dispatch_after(n, W, 'p'), args=ARGS9))
            return_locations.append(p13_fn('swift_llint_iter_next_value_slow14_%s' % name, 'llintIterNextValueSlow14_%s' % t,
                '  guard let p = callSlowPath(llint_slow_path_iterator_next_get_value, pc, cfr, pb) else { become llintThrow(%s) }\n' % PASS
                + p13_dispatch_after(n, W, 'p', reload_b=True), args=ARGS9))
        return_locations.append(call_site_entry(name, tail_name(op, w)))
        return_location_flags.append('Lp14_%s:' % name)
# Op_instanceof's OSR-exit return point (after an inlined Symbol.hasInstance getter, the asm's
# .getHasInstanceInlinedGetterOSRReturnPoint): profile + store the getter's result as hasInstance, then the rest of the
# instruction (interpreter/GenericHelpers.swift instanceofAfterHasInstanceW, shared with the handler). Operands: dst +1, value +2,
# constructor +3, hasInstanceOrPrototype +4, hasInstanceValueProfile +5, prototypeValueProfile +6, metadataID +7;
# opcode ID 8, Metadata 32 / 8.
for w, W in ALLW:
    name = 'op_instanceof%s' % sfx(w); t = tail_name('instanceof', w)
    body = ('  let result = UInt64(pc)  // the return entry passes the getter\'s result in the pc slot\n'
            '  let pc = callSiteBytecodeOffset(cfr)\n'
            '  let bs = pb.stream(x24)\n  let f = cfr.open(x23)\n'
            '  md.profileValue(%(W)s.uns(bs, pc, 5), result)\n'
            '  let temp = %(W)s.reg(bs, pc, 4)\n  f.write(temp, result)\n'
            '  let meta = md.entry(8, %(W)s.uns(bs, pc, 7), size: 32, align: 8)\n'
            '  guard let p = instanceofAfterHasInstanceW(%(W)s.self, result, f.operandW(%(W)s.self, bs, pc, 3), meta, temp,\n'
            '      pc, cfr, x23, md, pb, numberTag, notCellMask) else { become llintThrow(%(P)s) }\n') % dict(W=W, P=PASS)
    return_locations.append(p13_fn('swift_llint_retloc_%s' % name, 'llintRetloc_%s' % t, body + p13_dispatch_after(7, W, 'p', reload_b=True), inline_never=False))
    return_locations.append(p15_retentry(name, t))
    return_location_inc.append('        SWIFT_RETENTRY %s' % name)
_cxx('SWIFT_LLINT_RETURN_POINTS_P14E', ' '.join(
    'macro(op_instanceof%s, op_instanceof, %s)' % (sfx(w), w or 'narrow') for w, _ in ALLW))
_cxx('SWIFT_LLINT_RETURN_LOCATIONS_P14D', ' '.join(
    'macro(op_%s%s, op_%s, %s)' % (op, sfx(w), op, w or 'narrow') for op in ITER14 for w, _ in ALLW))
_cxx('SWIFT_LLINT_RETURN_POINTS_P14', ' '.join(
    'macro(op_%s%s, op_%s, %s)' % (op, sfx(w), op, w or 'narrow') for op in OSR14 for w, _ in ALLW))
open(os.path.join(GEN, 'ReturnLocationEntries.swift'), 'w').write(mark_unsafe_calls('\n'.join(return_locations)))
# The C++ side, for LLIntSwiftReturnLocations.h: the call-site names and their opcode, width.
_cxx('SWIFT_LLINT_RETURN_LOCATIONS_P14', ' '.join(
    'macro(op_%s%s, op_%s, %s)' % (op, sfx(w), op, w or 'narrow') for op in CALL_RETURN_LOCATIONS for w, _ in ALLW))
write_if_changed(os.path.join(GEN, 'ReturnLocationShims.inc'), '\n'.join(return_location_inc) + '\n')

# ---------------------------------------------------------------------------
# The opcode map's entries for the Swift handlers, which were SwiftLLIntShims.s SWIFT_ENTRY (asm: x20 = the
# asm's PC in x4, x21 = cfr = x29, x22 = the narrow table, x23 = CodeBlock, x24 = CodeBlock +56, then b to the
# handler). Now Swift functions taking the asm's x0..x4 as preserve_none arguments 10..14 and becoming the handler
# directly (an arity change: register filing 93 ask 2, the become fork). x25..x28 are the LLInt's, as before. The
# entry names are every SWIFT_ENTRY in SwiftLLIntShims.s and the generated .inc files; the handler's Swift name is read from
# its @_silgen_name in the sources.
import glob
_src = ''.join(open(f).read() for f in sorted(glob.glob(os.path.join(HERE, '*', '*.swift'))) if not f.endswith('OpcodeMapEntries.swift') and '/ipint/' not in f)
_defs = dict(re.findall(r'@_silgen_name\("(swift_llint_[A-Za-z0-9_]+)"\)\s*\n(?:@[^\n]*\n)*\s*(?:@[A-Za-z0-9_]+(?:\([^)]*\))?\s+)*func ([A-Za-z0-9_]+)\(', _src))
_entries = sorted(set(m for f in [os.path.join(HERE, 'SwiftLLIntShims.s')] + sorted(glob.glob(os.path.join(GEN, '*.inc')))
                      for m in re.findall(r'^\s*SWIFT_ENTRY\s+(\S+)\s*$', open(f).read(), re.M)))
assert _entries, 'no SWIFT_ENTRY found'
opcode_map_entries = ['// GENERATED by scripts/generate-entries.py: the opcode map entries of the Swift handlers; see scripts/generate-entries.py.', '', 'import SwiftLLIntViews', '']
for e in _entries:
    target = _defs['swift_llint_' + e]  # KeyError = an entry without a Swift handler
    opcode_map_entries.append('@_silgen_name("swift_llint_entry_%s")\n@convention(preserve: "x19-x24,d8-d15")\n'
               '@_semantics("experimental.fp_lr_are_data")\n@inline(never)\n'
               'func llintEntry_%s(%s,\n    _ x0: UInt, _ x1: UInt, _ x2: UInt, _ x3: UInt, _ x4: UInt) {\n'
               '  let f = llintEntryFrame()\n'
               '  become %s(md, pb, numberTag, notCellMask, x4, f.cfr, f.table, f.codeBlock, f.x24, f.bounds)\n}\n'
               % (e, e, ARGS4, target))
open(os.path.join(GEN, 'OpcodeMapEntries.swift'), 'w').write('\n'.join(opcode_map_entries))
write_if_changed(os.path.join(GEN, 'ReturnLocationFlags.inc'), '\n'.join(return_location_flags + ['        .text']) + '\n')


# The opcodes and entry points with Swift handlers that are listed by hand rather than generated: the first opcodes
# ported, and the frame entry points (prologues, arity checks, trampolines, OSR-exit return points, VM entry glue).
HAND_OPCODES = ['op_mov', 'op_add', 'op_jless', 'op_loop_hint', 'op_check_traps', 'op_ret', 'op_call', 'op_call_ignore_result', 'op_sub', 'op_mul', 'op_inc', 'op_dec', 'op_jmp', 'op_jtrue', 'op_jfalse', 'op_jlesseq', 'op_jgreater', 'op_jgreatereq', 'op_jnless', 'op_jnlesseq', 'op_jngreater', 'op_jngreatereq', 'op_enter', 'op_get_by_id', 'op_put_by_id', 'op_get_by_val', 'op_resolve_scope', 'op_get_from_scope', 'op_bitand', 'op_bitor', 'op_bitxor', 'op_lshift', 'op_rshift', 'op_urshift', 'op_unsigned', 'op_to_this', 'op_mod', 'op_to_numeric', 'op_eq', 'op_neq', 'op_stricteq', 'op_nstricteq', 'op_jstricteq', 'op_jnstricteq', 'op_jeq', 'op_jneq', 'op_jeq_null', 'op_jneq_null', 'op_jundefined_or_null', 'op_jnundefined_or_null', 'op_get_length', 'op_put_by_val', 'op_div', 'op_put_to_scope', 'op_new_object', 'op_create_lexical_environment', 'op_in_by_val', 'op_switch_string']
FRAME_ENTRIES = ['llint_function_for_call_prologue', 'llint_function_for_construct_prologue', 'llint_function_for_call_arity_check', 'llint_function_for_construct_arity_check', 'js_trampoline_llint_function_for_call_arity_check_untag', 'js_trampoline_llint_function_for_call_arity_check_tag', 'js_trampoline_llint_function_for_construct_arity_check_untag', 'js_trampoline_llint_function_for_construct_arity_check_tag', 'llint_program_prologue', 'llint_module_program_prologue', 'llint_eval_prologue', 'llint_virtual_call_trampoline', 'llint_virtual_construct_trampoline', 'llint_virtual_tail_call_trampoline', 'llint_polymorphic_normal_call_trampoline', 'llint_polymorphic_closure_call_trampoline', 'llint_native_call_trampoline', 'llint_native_construct_trampoline', 'llint_internal_function_call_trampoline', 'llint_internal_function_construct_trampoline', 'normal_osr_exit_trampoline', 'checkpoint_osr_exit_trampoline', 'checkpoint_osr_exit_from_inlined_call_trampoline', 'array_sort_comparator_return_trampoline', 'llint_get_host_call_return_value', 'llint_throw_during_call_trampoline', 'llint_throw_from_slow_path_trampoline', 'llint_handle_uncaught_exception', 'fuzzer_return_early_from_loop_hint', 'llint_default_call_trampoline']

# The IPInt glue entry points in Swift (R4a: the six catch entries, ipint/IPIntCatch.swift; R4b: the function entry,
# ipint/IPIntEntry.swift). Each is its own opcode map entry, swift_<name> (swift_ipint_catch_entry, ...), with no
# g_swiftLLIntTable slot (no Swift LLInt handler dispatches to them).
IPINT_GLUE_ENTRIES = ['ipint_entry', 'ipint_catch_entry', 'ipint_catch_all_entry', 'ipint_table_catch_entry', 'ipint_table_catch_ref_entry', 'ipint_table_catch_all_entry', 'ipint_table_catch_allref_entry']
# Aliases (name, target): a glue label whose asm only branched to target; its map entry is swift_<target>.
IPINT_GLUE_ALIASES = [('ipint_trampoline', 'ipint_entry')]
# Wasm wrapper entries (opcodeMap[name] = swift_ipint_<name>: build-swift-llint.sh keeps only _swift_ipint_ /
# _swift_llint_ names external, and compile-ipint.sh checks the _swift_ipint_ functions).
IPINT_WRAPPER_ENTRIES = ['wasm_to_js_wrapper_entry']

def _items(names): return ' '.join('macro(%s)' % n for n in names)
def _names(name): return re.findall(r'macro\(([^)]*)\)', _cxx_lists[name])
_handled = HAND_OPCODES + _names('SWIFT_LLINT_OPCODES_P7') + _names('SWIFT_LLINT_OPCODES_P8') + _names('SWIFT_LLINT_OPCODES_P13') + FRAME_ENTRIES
_wide = _names('SWIFT_LLINT_OPCODES_WIDE') + _names('SWIFT_LLINT_OPCODES_WIDE_P13')
_lists = [
    ('SWIFT_LLINT_HANDLED_OPCODES', 'Opcodes and entry points with a narrow Swift handler (opcodeMap[op] = swift_llint_entry_<op>).', _items(_handled)),
    ('SWIFT_LLINT_WIDE_OPCODES', 'Opcodes with wide16 / wide32 Swift handlers.', _items(_wide)),
    ('SWIFT_LLINT_CALL_RETURN_LOCATIONS', 'Call opcodes: a Swift call site and return location each.', _cxx_lists['SWIFT_LLINT_RETURN_LOCATIONS_P14']),
    ('SWIFT_LLINT_ITERATOR_RETURN_LOCATIONS', 'Iterator opcodes, whose return locations continue the instruction after the call.', _cxx_lists['SWIFT_LLINT_RETURN_LOCATIONS_P14D']),
    ('SWIFT_LLINT_ACCESSOR_RETURN_POINTS', 'Property opcodes whose getter / setter calls OSR exit can return to (a return entry, no call site).', _cxx_lists['SWIFT_LLINT_RETURN_POINTS_P14']),
    ('SWIFT_LLINT_INSTANCEOF_RETURN_POINTS', 'op_instanceof\'s hasInstance call return point.', _cxx_lists['SWIFT_LLINT_RETURN_POINTS_P14E']),
    ('SWIFT_IPINT_GLUE_ENTRIES', 'IPInt glue entry points in Swift (opcodeMap[name] = swift_<name>, e.g. swift_ipint_catch_entry; ipint/IPIntCatch.swift, ipint/IPIntEntry.swift).', _items(IPINT_GLUE_ENTRIES)),
    ('SWIFT_IPINT_GLUE_ALIASES', 'IPInt glue labels whose asm only branched to another glue entry (opcodeMap[name] = swift_<target>).', ' '.join('macro(%s, %s)' % p for p in IPINT_GLUE_ALIASES)),
    ('SWIFT_IPINT_WRAPPER_ENTRIES', 'Wasm wrapper entry points in Swift (opcodeMap[name] = swift_ipint_<name>; ipint/IPIntWasmToJS.swift).', _items(IPINT_WRAPPER_ENTRIES)),
]
_hdr = ['// GENERATED by scripts/generate-entries.py; edit that, not this file.',
        '// The lists of opcodes and entry points the Swift LLInt handles, for llint/LLIntData.cpp and',
        '// llint/LLIntSwiftReturnLocations.h.', '', '#pragma once', '']
for name, doc, items in _lists:
    _hdr += ['// ' + doc, '#define %s(macro) %s' % (name, items), '']
write_if_changed(os.path.join(GEN, 'SwiftLLIntOpcodeLists.h'), '\n'.join(_hdr))
