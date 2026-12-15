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

# check-unsafe-boundary.py --views <view files> --others <other files>: refuses Swift LLInt / IPInt code that reaches
# memory, a code pointer or a register from an unchecked integer without writing `unsafe`.
#
# Known limitations. This is a text checker for accidental misuse and regressions within one Swift module, not a
# boundary an adversarial author cannot cross. It reads source text with regular expressions and a few fixpoints; it
# does not type-check, resolve names or follow values through memory. What it cannot catch includes:
# - a handler that `become`s (or calls) another handler or an asm entry with forged register arguments (mb / bc / mc,
#   cfr, pb, an entry address): the trust model takes an entry point's register parameters as given, and only the
#   receiving handler's own `unsafe` (IPIntMemoryBounds(mb, bc), CallFrame(atAddress:), ...) is counted;
# - an address that reaches a conversion through a value the guard does not trace: the result of a safe function or
#   of a member call, a stored property of a type declared outside the views (`struct W { var a: UInt }` with a method
#   using `a`), an implicit member of `self` in an extension of an integer type (only `self` itself is a parameter), a
#   binding other than `let` / `var` / an assignment / a tuple pattern / for-in (`if case let`, a switch pattern), or
#   a name a local shadows;
# - the claims behind every `@safe` and every index contract (the guard makes each one stated and listed; it cannot
#   check them), and anything C does with an integer it is handed (llintCPointer, ipintCPointer, cPtr, uintptr_t);
# - anything a determined author can spell that strict memory safety does not model and this file does not name:
#   underscored attributes and Builtins it has not been taught, a function value made other than by a closure literal
#   and handed on (an entry point taken as a value, `let h = entryName; h(x)`, is an ordinary call rule 7d does not
#   see), a symbol bound in another module or language, a closure the brace heuristic misreads.
# A hard boundary would need the views in a Swift module of their own, exporting only the safe API and the @unsafe
# primitives, so that the compiler, not this script, refuses a forged view, an assignment to a view's stored property
# and a call of a raw helper. That costs: (1) mangled names: every view type and primitive is mangled with the new
# module's name (the @_silgen_name handlers and entry points keep their symbols), so the per-function comparisons
# (cmp-disasm.py, the linked-object identity) have no like-named baseline for the first such change; (2) cross-module
# inlining: every primitive a handler inlines must be @inlinable (or @_alwaysEmitIntoClient) with every type it
# touches @usableFromInline, which puts the views' internals back in the client's reach as inlined code and must be
# shown to give the same machine code (frameless handlers, no added calls or frames); (3) build changes:
# compile-llint.sh, compile-ipint.sh and build-swift-llint.sh build, check and link a second Embedded Swift module
# (-wmo per module), the CMake and Xcode SwiftLLInt rules gain it, and the views' C imports (SwiftLLIntBridge.h) go
# with them.
#
# The compiler (-strict-memory-safety -Werror StrictMemorySafety) makes every use of an unsafe construct write
# `unsafe`, but a function that is not marked @unsafe can wrap one and take any integer as an address, and then
# its callers write nothing: the count drops and nothing is safer. Refused here:
#
# 1. In a view file, a function or init that is visible outside the file (not private / fileprivate) and turns one of
#    its integer parameters (see below the rules: UInt / Int of any width, raw and typed pointers, optionals, tuples)
#    into a pointer or a code pointer, unless it is marked @unsafe (its callers write `unsafe` and are
#    counted) or @safe (it checks the address itself, takes it from a source whose type carries the proof, or adds an
#    index from validated bytecode or metadata to a structure it owns; the comment above it says which). "Turns into
#    a pointer": the parameter, or a local computed from it, appears anywhere in the argument of an address conversion
#    (inttoptr, a file's raw-pointer helper, an Unsafe*Pointer init, an unsafeBitCast to anything but a value type, or
#    a call of another such function, with or without `self.`), or in an argument of an @unsafe function visible
#    outside its file (a register write, a record access, which take every parameter on trust), or an init stores it
#    into a field that is such a base. An argument of a member call (`f.value(slot)`) is that view's read, not an
#    address computed from the parameter, and an index a private @unsafe helper adds to a base its view owns
#    (IPIntStack.slot) is not followed. Also refused: such a function that writes a machine register (sp, fp, lr,
#    x19, x9, x10) without either mark, and a view struct visible outside its file with stored properties and no init
#    of its own (its inits are written out, so their access is stated).
# 1b. In a view file, a stored property of a struct that any other file could assign: every instance stored property
#    is private, fileprivate, or `fileprivate(set) var` / `private(set) var`. Within one module an initializer written
#    in an extension in any file may assign a struct's stored properties directly (`extension JSCellView { init(at a:
#    UInt) { raw = a } }`), so an internal `let raw: UInt` lets any file make a view of any address without `unsafe`,
#    whatever access its declared inits have.
# 1c. In a view file, a stored pointer (Unsafe*Pointer, Builtin.RawPointer, OpaquePointer) of a struct readable from
#    another file: it is private or fileprivate outright, not only its setter. An `unsafe` that names an @unsafe
#    function passes rule 2, and a pointer read in the same statement (`unsafe f(inst.base.load(...))`) would ride on
#    it uncounted; with the getter fileprivate the compiler refuses the read.
# 2. Outside the view files, an `unsafe` that does anything but call a function marked @unsafe (in a view file or in
#    a file of the same module): its statement must name one, and must not name a raw pointer operation itself.
# 3. Outside the view files, a raw pointer operation, with or without `unsafe` (an Unsafe*Pointer, unsafeBitCast,
#    inttoptr, a Builtin memory access, call-returning-to or register write: strict memory safety does not see the
#    Builtin ones). Any Builtin other than arithmetic, comparison, conversion and vector operations on values, the
#    LLVM intrinsics that take no memory (int_*, but int_mem*), zeroInitializer and register reads counts as one:
#    Builtin.reinterpretCast / bitcast / castReference make a view, a pointer or a code pointer from an integer, and
#    strict memory safety does not check them either. So does naming RawBackedView (a type conforming to it outside
#    the view files would get its load / store at any `raw`), and an init in an extension of a type declared in a view
#    file (it could only delegate to that type's visible inits today, but it is where a forged view would be made).
#    Also: Builtin.zeroInitializer except for a declared Builtin value type (it makes an all-zero view or bounds pair
#    otherwise), the raw pointer methods no view function shares (.storeBytes, .loadUnaligned, .load(fromByteOffset:
#    / as:), .pointee, .advanced(by:), copyMemory, ...), and the imported inits of the C pointer structs
#    (SwiftLLIntCPtr / SwiftIPIntPtr): an integer handed to C++ as a pointer is made by llintCPointer / ipintCPointer
#    / a view's cPtr, so each is named at one of them (C dereferences it unchecked: a stated residual). And naming one
#    of the bridge header's raw-store C helpers (swift_llint_set_indexing_bits, swift_llint_zero_word_post /
#    zero_pair_post / dc_zva_post), which store through a uintptr_t: only the views call them.
# 4. Outside the view files, a function (other than an entry point: @_silgen_name / @_cdecl with a body, defining a
#    symbol of the entry namespace ENTRY_SYMBOL, whose parameters are the interpreter's registers, which asm, a table or
#    C++ set) that passes one of its own address-width parameters (or a local computed from one) anywhere in an
#    argument of an @unsafe function, unless it is marked @unsafe itself: an @unsafe function takes every parameter on
#    trust (an address, or the mask, base or count its check relies on). This includes a subscript, and a computed
#    property, method or subscript whose address is `self` in an extension of an integer or pointer type (or a
#    typealias of one), and a function given another @_silgen_name / @_cdecl symbol (refused by rule 7a as well).
#    @safe exempts nothing here (rule 7b).
# 5. In a view file, a function visible outside the file that stores one of its integer parameters (or a local
#    computed from one) into memory as the value written (storeBytes(of:), an atomic store, a subscript assignment,
#    RawBackedView.store), unless it is marked @unsafe (the slot is one a view, the asm or C++ reads as an address, a
#    bound, a code pointer or a structure) or @safe (the slot holds a plain value: a JSValue, a counter, a Wasm value).
#    The views' reads trust what they read, so an unmarked write is how a safe call launders an integer into a slot a
#    trusted read turns into a pointer (FrameSpan.write then bytecodeCellOperand; RawBackedView.store of a butterfly
#    field then JSCellView.butterfly). And such a function whose parameter reaches a register write is @unsafe, not
#    @safe, unless it is an IPIntStack SP-upward drop that bounds the new SP against IPIntRegs.fp() and traps via
#    Builtin.int_trap() (so repeated calls cannot move SP above the frame's callee-save floor).
#    A private, unmarked helper that stores its parameter (MetadataEntry.setU32) counts as a store, to a fixpoint.
# 6. In a view file, a function or computed property visible outside the file that makes a view, a TailPtr, a code
#    pointer or a span (start or count) of a word it reads from a writable frame slot or the value stack
#    (FrameSpan.read / value / operand / thisValue / argumentValue, an IPIntStack slot), unless it is @unsafe: those
#    slots hold whatever the interpreter last stored there (FrameSpan.bytecodeCellOperand). Header and callee-save
#    slots [-4, 5) are excluded by FrameSpan.write and written only by @unsafe setters / prologues / typed
#    storeCalleeSaves, so reads strictly of [-4, 5) may be @safe.
# 6b. In a view file, any function (private ones too) that applies JSCellView(address:) to a word other than a view's
#    own `raw`, unless it is @unsafe (a safe setter can store a JSValue in that slot: a property, a lexical variable,
#    an internal field such as a StringObject's value) or @safe (the comment names a field only C++ or an @unsafe view
#    function writes). The guard cannot tell which a field is; it makes each such read a stated claim.
# 6c. In a view file, a function visible outside the file whose parameter (or a local from one) selects whether a word
#    is dereferenced: it appears in the condition of an if / guard / switch / ternary whose arm loads a pointer from
#    memory (IPIntInstance.globalPtr's binding mode), directly or through a helper it passes the parameter to. Such a
#    function is @unsafe, never @safe: the other mode's safe write puts any integer in the slot.
# 7. Outside the view files, what strict memory safety does not model: (a) a body-less @_silgen_name or any @_extern
#    declaration (it binds any symbol to a signature of the author's choosing: `@_silgen_name("memcpy") func f(_ d:
#    UInt, _ s: UInt, _ n: Int) -> UInt` is callable with integers and no `unsafe`; the interpreter's own declarations
#    of the asm entries and return stubs are in the view files), or @_silgen_name / @_cdecl defining a symbol outside
#    ENTRY_SYMBOL; (b) @safe (the views' claim, checked by their rules; elsewhere it would only exempt a wrapper);
#    (c) `unsafe` inside a closure (the guard does not parse a closure's parameters, so `let p = { (a: UInt) in unsafe
#    IPIntRecord.load(a) }` would cover every later `p(x)`; a local function is parsed, and is marked @unsafe);
#    (d) in any file, an ordinary call of an entry point (only `become`, the asm, a table or C++ enter one, so its
#    exemption from rule 4 cannot make it a helper).
# "Integer parameter" (rules 1, 4, 5): UInt / Int of any width, a raw or typed pointer, or an integer typealias of one
# (`typealias Addr = UInt`), spelled with or without `Swift.`; an optional of one (`T?`, `T!`, `Optional<T>`); a tuple
# of address-width integers; or the function's own generic parameter type (RawBackedView.store's value). Subscripts
# are parsed like functions (their parameters too). A span made with
# _unsafeStart converts its count as well as its start, and a view field that reaches a span's count (FrameSpan's
# locals / count, LLIntBounds', OwnedStorage's) is a bound: an init storing a parameter into one converts it. Operators
# (IPIntPC + Int) and computed properties are checked like functions. "A local computed from one": a declaration, a
# later assignment or compound assignment, a tuple pattern (every name it binds) or a for-in variable whose value
# mentions a tainted name.
# A heuristic over the source text, not a type checker: an address that reaches a conversion through the return value
# of a safe function, through a member call's result, or through a stored property of a non-view type, is not traced.
import re
import sys

DEBUG = False

PTYPE_NAMES = (r'UInt64|Int64|UInt32|Int32|UInt16|Int16|UInt8|Int8|UInt|Int|UnsafeRawPointer|UnsafeMutableRawPointer|'
               r'Builtin\.RawPointer|Unsafe(?:Mutable)?Pointer<[^<>]*>')


def ptypes(aliases=()):
    # An address-width parameter type: one of PTYPE_NAMES or an integer typealias (main() collects them), with or
    # without `Swift.`, as itself, `T?`, `T!` or `Optional<T>` (also `Swift.Optional<T>`).
    names = '|'.join([re.escape(a) for a in sorted(aliases, key=len, reverse=True)] + [PTYPE_NAMES])
    t = r'(?:Swift\.)?(?:' + names + r')(?![\w.])'
    return r'(?:(?:Swift\.)?Optional\s*<\s*' + t + r'\s*>|' + t + r'[?!]?)'


PTYPES = ptypes()
BASE_CONV = ['llintRawPtr', 'llintMutPtr', 'llintU64Ptr', 'ipintRawPtr', 'ipintMutPtr', 'Builtin.inttoptr_Word',
             'unsafeBitCast', 'UnsafeRawPointer', 'UnsafeMutableRawPointer', 'UnsafePointer', 'UnsafeMutablePointer']
VALUE_CAST = re.compile(r'\bto:\s*(?:Builtin\.Vec\w+|SIMD\d+<\s*(?:UInt|Int|Float|Double)\d*\s*>|(?:UInt|Int|Float|Double|Bool)\w*)\.self')
RAW_OPS = re.compile(r'\b(Unsafe\w*Pointer|unsafeBitCast|inttoptr\w*|assumingMemoryBound|bindMemory|withUnsafe\w*|'
                     r'_overrideLifetime|unsafeLoad\w*|_unsafeStart|Builtin\.(?:load\w*|store\w*|atomic\w*|cmpxchg\w*|'
                     r'call\w*ReturningTo\w*|RawPointer|write\w+))\b')
SPAN_CONV = r'(?<![\w.])(?:Mutable)?(?:Raw)?Span\s*(?:<[^>]*>)?\s*\(\s*_unsafeStart\s*:'
# Writable frame slots and IPInt value-stack slots (FrameSpan.write excludes [-4, 5) on CallFrame, so CallFrame's own
# header/callee-save reads strictly within [-4, 5) are not in FRAME_WORDS, while thisValue at slot 5, argumentValue
# reading [cfr+5, ...), and CalleeFrameView's headerSpan() / calleeValue / codeBlockBits / codeBlockAddress /
# argCountIncludingThis at [cfr - argv + 2 .. +4] stay tainted).
FRAME_WORDS = re.compile(r'(?<![\w])(?:read|value|operand|operandW|valueW|thisValue|argumentValue|headerSpan)\b\s*\(?|'
                         r'\b(?:st|IPIntStack\(\))\.(?:u64|u32|v128)\s*\(')
CALLEE_HEADER_WORDS = re.compile(r'(?<![\w])(?:calleeValue|codeBlockBits|codeBlockAddress|argCountIncludingThis)\b')
CALLEE_HEADER_DOTTED = re.compile(r'(?<!\bself)\.(?:calleeValue|codeBlockBits|codeBlockAddress|argCountIncludingThis)\b')
REG_WRITE = re.compile(r'\bBuiltin\.(?:write\w+|load(?:X19ToX24|D8ToD15))\b')
# The Builtins a file outside the views may use: operations on values (no address, no type pun) and register reads.
BUILTIN_VALUE_OK = re.compile(
    r'(?:Vec\d+x\w+|Int\d+|FPIEEE\d+|Word|zeroInitializer|int_trap|read\w+|'
    r'(?:sext|zext|trunc|add|sub|mul|sdiv|udiv|srem|urem|and|or|xor|shl|lshr|ashr|fadd|fsub|fmul|fdiv|frem|fneg|'
    r'sitofp|uitofp|fptosi|fptoui|fptrunc|fpext)_\w+|(?:cmp|fcmp)_\w+|int_(?!mem)\w+)')


# Raw pointer methods whose spelling no view function shares (IPIntRecord.load takes an address first, so `.load(`
# alone is not one): on a pointer a view leaked, they would ride on an `unsafe` that names an @unsafe function.
RAW_METHODS = re.compile(r'\.(?:storeBytes|loadUnaligned|copyMemory|initializeMemory|moveInitialize\w*)\s*\(|'
                         r'\.load\s*\(\s*(?:fromByteOffset|as)\s*:|\.pointee\b|\.advanced\s*\(\s*by\s*:')
# The C pointer structs' imported memberwise inits: an integer handed to C++ as a pointer is made only by the views'
# llintCPointer / ipintCPointer / cPtr, so each is named at one of them.
C_PTR_INIT = re.compile(r'(?<![\w.])(SwiftLLIntCPtr|SwiftIPIntPtr)\s*\(')
# Builtin.zeroInitializer outside the views only for a declared Builtin value type (`let z: Builtin.Int1 = ...`): it
# makes a value of any type, a view or a bounds pair included.
ZERO_INIT_OK = re.compile(r':\s*Builtin\.(?:Int\d+|Vec\d+x\w+|FPIEEE\d+|Word)\s*=\s*Builtin\.zeroInitializer\s*\(\s*\)')
# The C helpers of SwiftLLIntBridge.h that store through a uintptr_t they are given (JSCell::setStructure's indexing-byte
# compare-and-swap, and the sanitizeStack fill's post-incrementing stores): C dereferences the integer unchecked, so
# outside the view files naming one (a call, or a reference to call later) is a raw store.
RAW_C_HELPERS = re.compile(r'\b(swift_llint_set_indexing_bits|swift_llint_zero_word_post|swift_llint_zero_pair_post|'
                           r'swift_llint_dc_zva_post)\b')
# The symbols an entry point outside the view files may define (@_silgen_name / @_cdecl with a body): the handlers and
# stubs the asm, the dispatch tables and C++ call, and the C entry points of VMEntry. A function given another symbol
# is not an entry point (rule 4 applies to it, and the guard refuses the attribute).
ENTRY_SYMBOL = re.compile(r'swift_llint_\w+|swift_ipint_\w+|swift_wasm_ipint_\w+|vmEntry\w+|sanitizeStackForVMImpl|'
                          r'enterWebAssemblySuspendingFunction|pinballHandler(?:Fulfill|Reject)Function|wasm_restore_frame_return')
# Types whose `self` is an address-width integer (rule 4 and rules 1 / 5 take it as a parameter of a method or
# computed property in an extension of one): the integer and pointer types, the integer protocols, and any typealias of
# one (added by main()).
INT_OWNERS = set(['UInt', 'Int', 'UInt64', 'Int64', 'UInt32', 'Int32', 'UInt16', 'Int16', 'UInt8', 'Int8',
                  'UnsafeRawPointer', 'UnsafeMutableRawPointer', 'UnsafePointer', 'UnsafeMutablePointer', 'OpaquePointer',
                  'BinaryInteger', 'FixedWidthInteger', 'UnsignedInteger', 'SignedInteger', 'Numeric',
                  'AdditiveArithmetic', 'Strideable', 'Optional'])


def raw_op(code):
    # The raw pointer operation a line outside the view files names, or None.
    m = RAW_OPS.search(code)
    if m:
        return m.group(1)
    m = RAW_METHODS.search(code)
    if m:
        return m.group(0).strip()
    m = C_PTR_INIT.search(code)
    if m:
        return m.group(1) + ' init (use llintCPointer / ipintCPointer / a view\'s cPtr)'
    m = RAW_C_HELPERS.search(code)
    if m:
        return m.group(1) + ' (a C store through a uintptr_t)'
    for bm in re.finditer(r'\bBuiltin\s*\.\s*(\w+)', code):
        if bm.group(1) == 'zeroInitializer' and ZERO_INIT_OK.search(code):
            continue
        if bm.group(1) == 'zeroInitializer' or not BUILTIN_VALUE_OK.fullmatch(bm.group(1)):
            return 'Builtin.' + bm.group(1)
    if re.search(r'\bRawBackedView\b|\._rawValue\b', code):
        return 'RawBackedView / _rawValue'
    return None
DECL = re.compile(r'^(\s*)((?:@\w+(?:\([^)]*\))?\s+)*)((?:(?:public|private|fileprivate|internal|static|mutating|'
                  r'nonmutating|consuming|borrowing|override|final)\s+)*)(func\s+([A-Za-z_]\w*|[-+*/%<>=!&|^~.]+)|(init)[?!]?|(subscript))\s*'
                  r'(?:<[^>]*>)?\s*\(')
# A computed property (`var codeBlockView: CodeBlockView { ... }`): a function without parameters for rule 6.
PROP = re.compile(r'^(\s*)((?:@\w+(?:\([^)]*\))?\s+)*)((?:(?:public|private|fileprivate|internal|static|final)\s+)*)'
                  r'var\s+(\w+)\s*:[^={\n]*\{')
TYPE_DECL = re.compile(r'^(\s*)(?:@\w+(?:\([^)]*\))?\s+)*(?:(?:private|fileprivate|public|internal|final)\s+)*'
                       r'(?:struct|enum|extension|class)\s+(?:\w+\.)*(\w+)')
CASTS = ('UInt', 'UInt64', 'UInt32', 'UInt16', 'UInt8', 'Int', 'Int64', 'Int32', 'Int16', 'Int8')


def code_of(line):
    return line.split('//')[0]


def balanced(text, open_index):
    depth = 0
    for k in range(open_index, len(text)):
        if text[k] == '(':
            depth += 1
        elif text[k] == ')':
            depth -= 1
            if depth == 0:
                return text[open_index + 1:k]
    return text[open_index + 1:]


def names(expr):
    # Every identifier an expression mentions, other than a member after `.` and an argument label: an address
    # parameter anywhere in a conversion's argument (`ptr(0 &+ address)`, `ptr(UInt(fa.start) &+ mb)`) makes it a
    # conversion of that parameter.
    # A value read through a view's method (`f.value(slot)`, `cb.constant(index)`) is that view's read, not an address
    # derived from the argument, so the arguments of a member call are left out.
    s, k = '', 0
    for m in re.finditer(r'\.\s*[A-Za-z_]\w*\s*\(', expr):
        if m.start() < k:
            continue
        s += expr[k:m.start()] + ' '
        k = m.end() - 1 + len(balanced(expr, m.end() - 1)) + 2
    s += expr[k:]
    s = re.sub(r'\b[A-Za-z_]\w*\s*:(?!:)', ' ', s)
    # `self` is kept: it is a parameter of a method in an extension of an integer type (and is in no other tainted set).
    return set(m.group(1) for m in re.finditer(r'(?<![\w.])([A-Za-z_]\w*)', s)) - {'unsafe', 'try'}


class Func:
    pass


def parse(path):
    lines = open(path).read().split('\n')
    funcs = []
    types = []  # (indent, name, line)
    for i, line in enumerate(lines):
        tm = TYPE_DECL.match(line)
        if tm:
            types.append((len(tm.group(1)), tm.group(2), i))
        m = DECL.match(line)
        if not m:
            pm = PROP.match(line)
            if pm:
                funcs.append(computed_property(path, lines, i, pm, types))
            continue
        f = Func()
        f.path, f.line, f.text = path, i + 1, line.strip()
        attrs = m.group(2)
        k = i - 1
        while k >= 0 and re.match(r'^\s*(@\w+(\([^)]*\))?\s*)+$', lines[k]):
            attrs += ' ' + lines[k]
            k -= 1
        f.attrs, f.mods = attrs, m.group(3)
        f.attr_lines = set(range(k + 1, i + 1))
        f.private = bool(re.search(r'\b(private|fileprivate)\b', f.mods))
        f.public = bool(re.search(r'\bpublic\b', f.mods))
        f.unsafe = '@unsafe' in attrs
        f.safe = re.search(r'@safe\b', attrs) is not None
        sm = re.search(r'@(?:_silgen_name|_cdecl)\s*\(\s*"([^"]*)"', attrs)
        f.symbol = sm.group(1) if sm else None
        f.bodyless = is_bodyless(lines, i, m.end() - 1)
        # An entry point: a definition (with a body) of a symbol the asm, a dispatch table or C++ calls. Its parameters
        # are the interpreter's registers, which those set (rule 4 does not apply to it).
        f.entry = bool(f.symbol) and not f.bodyless and ENTRY_SYMBOL.fullmatch(f.symbol) is not None
        f.is_init = m.group(6) is not None
        f.is_subscript = m.group(7) is not None
        f.name = m.group(5) or ('subscript' if f.is_subscript else 'init')
        f.static = 'static' in f.mods
        indent = len(m.group(1))
        f.owner = None
        for ti, tn, tl in reversed(types):
            if ti < indent:
                f.owner = tn
                break
        sig, j = code_of(line)[m.end() - 1:], i
        if '{' in sig:
            j = len(lines)
        else:
            j += 1
        while j < len(lines):
            sig += ' ' + code_of(lines[j])
            if '{' in code_of(lines[j]):
                break
            j += 1
        head = sig.split('{')[0]
        params_part = head[1:]
        # A tuple of address-width integers (`fa: (address: UInt64, start: UInt64)`) is an address parameter too.
        tuple_params = set(m.group(1) for m in re.finditer(r'(\w+)\s*:\s*\(([^()]*)\)', params_part)
                           if m.group(2).strip() and all(re.fullmatch(r'\s*(?:\w+\s*:\s*)?' + PTYPES + r'\s*', e)
                                                         for e in m.group(2).split(',')))
        while re.search(r'\([^()]*\)', params_part):  # tuple and function types: not address parameters
            params_part = re.sub(r'\([^()]*\)', 'T', params_part)
        params_part = params_part.split(')')[0]
        lm = re.match(r'\s*(\w+)', params_part)
        f.first_label = lm.group(1) if lm else None
        f.params = set(re.findall(r'(\w+)\s*:\s*' + PTYPES + r'(?![\w.?])', params_part)) | tuple_params
        # A parameter of the function's own generic type (RawBackedView.store's `value: V`) may be an integer too.
        gm = re.search(r'(?:func\s+\w+|init[?!]?|subscript)\s*<([^>]*)>', line)
        for g in (re.findall(r'(\w+)\s*(?::[^,]*)?(?:,|$)', gm.group(1)) if gm else []):
            f.params |= set(re.findall(r'(\w+)\s*:\s*' + g + r'(?![\w.?<])', params_part))
        # A method in an extension of an integer or pointer type takes `self` as an address like any parameter
        # (`extension UInt { var frame: CallFrame { unsafe CallFrame(atAddress: self) } }`).
        if f.owner in INT_OWNERS and not f.static:
            f.params.add('self')
        f.plist = []
        for decl in params_part.split(','):
            pm = re.match(r'\s*(\w+)(?:\s+(\w+))?\s*:', decl)
            if pm:
                f.plist.append((pm.group(1), pm.group(2) or pm.group(1)))
        depth, started, body = 0, False, []
        for k in range(i, len(lines) if not f.bodyless else i):
            c = code_of(lines[k])
            body.append(c)
            depth += c.count('{') - c.count('}')
            if '{' in c:
                started = True
            if started and depth <= 0:
                break
        text = '\n'.join(body)
        f.body = text[text.index('{'):] if '{' in text else ''
        f.end = i + max(len(body), 1)
        funcs.append(f)
    return lines, funcs


def is_bodyless(lines, i, open_col):
    # Whether the declaration whose parameter list opens at lines[i][open_col] has no body: after the parameter list
    # and any return type, effects or where clause (which may continue on the following lines), something other than
    # `{` comes first (a blank line, an attribute, `#if` / `#else`, the next declaration).
    rest = '\n'.join(code_of(l) for l in lines[i:i + 60])
    depth = 0
    for k in range(open_col, len(rest)):
        if rest[k] == '(':
            depth += 1
        elif rest[k] == ')':
            depth -= 1
            if depth == 0:
                break
    else:
        return True
    after = rest[k + 1:]
    brace = after.find('{')
    seg = after if brace < 0 else after[:brace]
    pieces = seg.split('\n')
    cont = re.compile(r'\s*(?:->|throws\b|rethrows\b|async\b|where\b|[,&]|$)')
    for n, piece in enumerate(pieces[1:], 1):
        last = n == len(pieces) - 1 and brace >= 0
        if last and not piece.strip():
            continue  # the `{` opens its own line
        if not piece.strip() or not cont.match(piece) and not re.search(r'(?:->|,|&)\s*$', pieces[n - 1]):
            return True
    return brace < 0


def computed_property(path, lines, i, pm, types):
    f = Func()
    f.path, f.line, f.text = path, i + 1, lines[i].strip()
    attrs = pm.group(2)
    k = i - 1
    while k >= 0 and re.match(r'^\s*(@\w+(\([^)]*\))?\s*)+$', lines[k]):
        attrs += ' ' + lines[k]
        k -= 1
    f.attrs, f.mods = attrs, pm.group(3)
    f.private = bool(re.search(r'\b(private|fileprivate)\b', f.mods))
    f.public = bool(re.search(r'\bpublic\b', f.mods))
    f.unsafe = '@unsafe' in attrs
    f.safe = re.search(r'@safe\b', attrs) is not None
    f.entry, f.is_init, f.static = False, False, 'static' in f.mods
    f.symbol, f.bodyless, f.attr_lines = None, False, set(range(k + 1, i + 1))
    f.name, f.first_label, f.params, f.plist = pm.group(4), None, set(), []
    f.is_property = True
    f.owner = None
    for ti, tn, tl in reversed(types):
        if ti < len(pm.group(1)):
            f.owner = tn
            break
    if f.owner in INT_OWNERS and not f.static:
        f.params.add('self')
    depth, body = 0, []
    for k in range(i, len(lines)):
        c = code_of(lines[k])
        body.append(c)
        depth += c.count('{') - c.count('}')
        if depth <= 0:
            break
    text = '\n'.join(body)
    f.body = text[text.index('{'):]
    f.end = i + len(body)
    return f


def call_patterns(f, unqualified=False):
    # How a call of f is spelled at a call site (an init by its first argument label, to tell overloads apart).
    # unqualified: also a method's call from inside its own type, without `self.` (for the converter search, where
    # a false match only refuses more).
    if getattr(f, 'is_property', False):
        return [r'\.' + re.escape(f.name) + r'\b(?!\s*\()']
    if getattr(f, 'is_subscript', False):
        return []  # used as `x[i]`, which names nothing: answered for by its own mark, like an operator
    if not f.is_init and not re.match(r'[A-Za-z_]', f.name):
        return []  # an operator: its uses are not calls (it is answered for by its own mark)
    if f.is_init:
        if not f.owner:
            return []
        # `Owner(` anywhere, and `self.init(` (a delegating init in the same type, which unqualified covers)
        heads = [r'(?<![\w.])' + re.escape(f.owner)] + ([r'(?<![\w.])self\.init'] if unqualified else [])
        if f.first_label in (None, '_'):
            return [h + r'\s*\((?!\s*\w+\s*:(?!:))' for h in heads]
        return [h + r'\s*\(\s*' + re.escape(f.first_label) + r'\s*:(?!:)' for h in heads]
    if f.owner is None:
        return [r'(?<![\w.])' + re.escape(f.name) + r'\s*\(']
    if f.static:
        return [re.escape(f.owner) + r'\.' + re.escape(f.name) + r'\s*\(', r'(?<![\w.])' + re.escape(f.name) + r'\s*\(']
    return [r'\.' + re.escape(f.name) + r'\s*\('] + ([r'(?<![\w.])' + re.escape(f.name) + r'\s*\('] if unqualified else [])


def tainted_locals(f, base):
    # base and every local computed from a name in it, to a fixpoint: a declaration with an initial value (`let a =
    # p &+ 8`), a later assignment or compound assignment (`var a: UInt = 0; a = p`, `a += p`), each name a tuple
    # pattern binds (`let (a, _) = (p, 0)` taints a and every other name it binds), and a for-in loop variable.
    tainted = set(base)
    pats = [(re.compile(r'\b(?:let|var)\s+(\w+)\s*(?::[^=\n]*)?=\s*([^\n;]*)'), False),
            (re.compile(r'(?<![\w.])(\w+)\s*(?:&?[-+*/%]|[&|^]|<<|>>)?=(?![=])\s*([^\n;]*)'), False),
            (re.compile(r'\b(?:(?:let|var)\s*\(|\(\s*(?:let|var)\s+)([^()=]*)\)\s*(?::[^=\n]*)?=\s*([^\n;]*)'), True),
            (re.compile(r'\bfor\s+(?:case\s+)?(?:let\s+|var\s+)?\(?([\w\s,]+?)\)?\s+in\s+([^\n{]*)'), True)]
    changed = True
    while changed:
        changed = False
        for pat, multi in pats:
            for lm in pat.finditer(f.body):
                bound = set(re.findall(r'(?<![\w.])([A-Za-z_]\w*)', lm.group(1))) - {'let', 'var', '_'} if multi else {lm.group(1)}
                if bound - tainted and names(lm.group(2)) & tainted:
                    tainted |= bound
                    changed = True
    return tainted


BLOCK_HEADS = re.compile(r'(?:if|else|guard|for|while|repeat|switch|do|defer|catch|func|init|deinit|subscript|var|let|get|'
                         r'set|willSet|didSet|struct|enum|class|extension|protocol|actor|case|default)\b')
CONTINUES_AFTER = re.compile(r'(?:[-+*/%&|^=<>:,(\[.]|\s\?|->|\bin)\s*$')  # (a trailing `!` is a force unwrap)
CASE_LABEL = re.compile(r'\s*(?:case\b.*|default\s*):\s*$')
CONTINUES_BEFORE = re.compile(r'\s*(?:->|\.(?!\.)|throws\b|rethrows\b|async\b|where\b|&&|\|\||\?\?|[=!<>]=|[-+*/%&|^<>?:=]\s)')


def closure_ranges(text):
    # The (start, end) offsets of every closure body in comment- and string-free text: a `{` that does not open a
    # declaration's body, a type, an accessor or a control-flow block. It follows `=`, `(`, `,`, `[`, `:`, `?`, `return`
    # or `in`, or it is a trailing closure: the statement it ends begins with none of those keywords.
    out, stack = [], []
    for i, ch in enumerate(text):
        if ch == '{':
            stack.append((i, is_closure_brace(text, i)))
        elif ch == '}' and stack:
            start, closure = stack.pop()
            if closure:
                out.append((start, i))
    return out


def is_closure_brace(text, i):
    before = text[:i].rstrip()
    if not before:
        return False
    # (`?` only as a ternary's, after a space: `-> UInt? {` is an optional return type.)
    if before[-1] in '=(,[:' or re.search(r'\s\?$|(?<![\w.])(?:return|in)$', before):
        return True
    # The statement the brace ends: back to a `{`, `}` or `;` outside parentheses, or to a line break that does not
    # continue the statement.
    depth, k = 0, len(before) - 1
    while k >= 0:
        c = before[k]
        if c in ')]':
            depth += 1
        elif c in '([':
            depth -= 1
        elif depth <= 0 and c in '{};':
            break
        elif depth <= 0 and c == '\n':
            line_start = before.rfind('\n', 0, k) + 1
            prev = before[line_start:k]
            if CASE_LABEL.match(prev) or not CONTINUES_AFTER.search(prev) and not CONTINUES_BEFORE.match(before[k + 1:]):
                break
        k -= 1
    head = before[k + 1:].strip()
    head = re.sub(r'^(?:@\w+(?:\([^)]*\))?\s*|(?:public|private|fileprivate|internal|static|mutating|nonmutating|'
                  r'override|final|lazy|nonisolated|indirect|convenience|required|open)(?:\(set\))?\s+|\w+\s*:\s*(?=for\b|while\b|repeat\b|do\b))+', '', head)
    if not BLOCK_HEADS.match(head):
        return True
    # `let g = f {` / `var x = { ... }()`: a declaration whose initial value is the closure.
    if re.match(r'(?:let|var)\b', head) and re.search(r'(?<![=!<>])=(?!=)', head):
        return True
    return False


def q_is_local(g, p):
    # A function of file p that is not a member of a type (a top-level or local function).
    return g.path == p and g.owner is None and not getattr(g, 'is_property', False)


def top_level_args(arg):
    out, depth, cur = [], 0, ''
    for ch in arg:
        if ch in '([{':
            depth += 1
        elif ch in ')]}':
            depth -= 1
        if ch == ',' and depth == 0:
            out.append(cur)
            cur = ''
        else:
            cur += ch
    out.append(cur)
    return [a for a in out if a.strip()]


class Converter:
    # A callee that makes a pointer or a code pointer of some of its arguments: `positions` None for a base
    # conversion (its first argument), else the parameters (label, name) of a view function that it converts.
    def __init__(self, pattern, params=None, positions=None):
        self.pattern, self.params, self.positions = pattern, params, positions


def address_arguments(conv, arg):
    args = top_level_args(arg)
    if conv.positions is None:
        return args[:1]
    if conv.positions == 'all':
        return args
    out, k = [], 0
    for a in args:
        lm = re.match(r'\s*(\w+)\s*:(?!:)', a)
        label = lm.group(1) if lm else '_'
        while k < len(conv.params) and conv.params[k][0] != label:
            k += 1  # a defaulted parameter left out
        if k == len(conv.params):
            break
        if k in conv.positions:
            out.append(a)
        k += 1
    return out


def conversions(text, convs):
    # (converter, call text with all its arguments, address argument) for each call of a converter in text.
    for conv in convs:
        for cm in re.finditer(conv.pattern, text):
            open_index = text.index('(', cm.start())
            args = balanced(text, open_index)
            for a in address_arguments(conv, args):
                yield conv, text[cm.start():cm.end()] + args, a


def base_converters():
    out = []
    for n in BASE_CONV:
        if n in ('UnsafePointer', 'UnsafeMutablePointer'):
            out.append(Converter(r'\b' + n + r'(?:<[^>]*>)?\s*\('))
        else:
            out.append(Converter(r'(?<![\w.])' + re.escape(n) + r'\s*\('))
    # A span over raw memory: its start and its count are both the proof (a caller's count reads or writes past the
    # end as surely as a caller's start), so every argument is an address argument.
    out.append(Converter(SPAN_CONV, None, 'all'))
    # A machine-register write: a field stored by an init and later written to a register (SavedCallee.value) is also
    # an address/proof field.
    out.append(Converter(r'\bBuiltin\.write\w+\s*\('))
    return out


def converted_params(f, convs, address_fields):
    tainted = tainted_locals(f, f.params)
    hits = set()
    for conv, callee, arg in conversions(f.body, convs):
        if callee.startswith('unsafeBitCast') and VALUE_CAST.search(callee):
            continue
        hit = names(arg) & tainted
        if hit:
            hits |= hit
            if DEBUG:
                print('   %s:%d %s)' % (f.path, f.line, callee[:100]))
    if f.is_init:
        for sm in re.finditer(r'(?:unsafe\s+)?self\.(\w+)\s*=\s*([^\n;]*)', f.body):
            if sm.group(1) in address_fields and names(sm.group(2)) & tainted:
                hits |= names(sm.group(2)) & tainted
    return hits


def converters_of(f, hits):
    # f's parameters whose argument is (or reaches, through locals) a converted name.
    positions = set()
    for k, (label, name) in enumerate(f.plist):
        if name in hits or name in f.params and tainted_locals(f, {name}) & hits:
            positions.add(k)
    return [Converter(pat, f.plist, positions) for pat in call_patterns(f, True)] if positions else []


def writes_of(f, tainted):
    # The tainted names among the values f writes to memory: storeBytes(of:), an atomic store's value, a subscript
    # assignment (a span or a pointer), RawBackedView.store's value.
    hits, body = set(), f.body
    for m in re.finditer(r'\.storeBytes\s*\(', body):
        args = top_level_args(balanced(body, body.index('(', m.start())))
        if args:
            hits |= names(re.sub(r'^\s*of\s*:', '', args[0])) & tainted
    for m in re.finditer(r'\bBuiltin\.atomicstore\w*\s*\(', body):
        args = top_level_args(balanced(body, body.index('(', m.start())))
        if len(args) > 1:
            hits |= names(args[1]) & tainted
    for m in re.finditer(r'(?<![\w.])store\s*\(|\.store\s*\(', body):
        args = top_level_args(balanced(body, body.index('(', m.start())))
        if len(args) == 2 and re.match(r'\s*\w+Fields\.', args[0]):
            hits |= names(args[1]) & tainted
    for m in re.finditer(r'\]\s*=(?!=)\s*([^\n;}]*)', body):
        hits |= names(m.group(1)) & tainted
    return hits


def stored_properties(text):
    # (line, struct, property, declaration) for each instance stored property of a struct (at the struct's own brace
    # depth, not static, no accessor body) in comment-free text.
    out, stack, seg, seg_line, line_no, skip = [], [], '', 1, 1, 0
    def flush():
        decl = seg.strip()
        m = re.match(r'^((?:@\w+(?:\([^)]*\))?\s+)*)((?:(?:public|internal|private|fileprivate)(?:\(set\))?\s+|'
                     r'nonisolated\s+|final\s+)*)(let|var)\s+(\w+)\s*:([^=]*)', decl)
        if m and stack and stack[-1][0] == 'struct' and not re.search(r'\b(?:static|class)\b', m.group(2)):
            out.append((seg_line, stack[-1][1], m.group(4), m.group(1) + m.group(2) + m.group(3), m.group(5).strip()))
    for k, ch in enumerate(text):
        if ch == '\n':
            line_no += 1
        if skip:
            skip += {'{': 1, '}': -1}.get(ch, 0)
            continue
        if ch == '{':
            if stack and stack[-1][0] == 'struct' and re.match(r'^\s*(?:@\w+(?:\([^)]*\))?\s+)*(?:\w+\s+)*(?:let|var)\s', seg):
                # an accessor body or initial-value closure: this declaration is not a plain stored property unless
                # it is `= ...`; a `{` straight after the type makes it computed (or observed: refused below anyway)
                if not re.search(r'=', seg):
                    seg = ''
                    skip = 1
                    continue
            sm = re.search(r'\b(struct|enum|class|extension|protocol)\s+(\w+)[^{]*$', seg)
            stack.append((sm.group(1), sm.group(2)) if sm else ('other', None))
            seg, seg_line = '', line_no
            continue
        if ch == '}':
            flush()
            if stack:
                stack.pop()
            seg, seg_line = '', line_no
            continue
        if ch in '\n;':
            flush()
            seg, seg_line = '', line_no if ch == ';' else line_no
            continue
        seg += ch
    return out


def main(argv):
    views = argv[argv.index('--views') + 1:argv.index('--others')] if '--others' in argv else argv[argv.index('--views') + 1:]
    others = argv[argv.index('--others') + 1:] if '--others' in argv else []
    # Integer typealiases (`typealias Addr = UInt`, and one of another): `self` in an extension of one, and a parameter
    # of one, is an address (PTYPES is rebuilt with their names), to a fixpoint.
    global PTYPES
    sources = ['\n'.join(code_of(l) for l in open(q).read().split('\n')) for q in views + others]
    aliases = set()
    while True:
        found = set(tm.group(1) for src in sources for tm in re.finditer(
            r'^[ \t]*(?:(?:public|private|fileprivate|internal)\s+)?typealias\s+(\w+)\s*=\s*' + PTYPES + r'[ \t]*$', src, re.M))
        if found <= aliases:
            break
        aliases |= found
        PTYPES = ptypes(aliases)
    INT_OWNERS.update(aliases)
    parsed = {p: parse(p) for p in views + others}
    view_funcs = [f for p in views for f in parsed[p][1]]
    # Separate view modules (SwiftLLIntViews / SwiftIPIntViews): only `public` declarations are visible to --others;
    # `internal` helpers/inits (including @inlinable/@usableFromInline) are compiler-enforced module-private.
    for f in view_funcs:
        if not f.public:
            f.private = True
    view_types = set(m.group(1) for p in views for m in re.finditer(
        r'^\s*(?:@\w+(?:\([^)]*\))?\s+)*(?:(?:private|fileprivate|public|internal|final)\s+)*(?:struct|enum|class)\s+(\w+)',
        open(p).read(), re.M))

    # Fields of view types that are the base of a conversion (`llintRawPtr(raw)`, `ipintRawPtr(address)`), and every
    # stored pointer.
    address_fields = set()
    view_text = {}
    conv_words = set()  # every identifier (members too) in the argument of a base conversion in a view file
    for p in views:
        text = '\n'.join(code_of(l) for l in parsed[p][0])
        view_text[p] = text
        for _, _, arg in conversions(text, base_converters()):
            conv_words |= set(re.findall(r'[A-Za-z_]\w*', arg))
        # and the identifiers a local in a conversion's argument was computed from (`let c = Int(count)`, then
        # `Span(_unsafeStart: p, count: c)`): a field read into such a local is a base or a bound all the same
        for f in parsed[p][1]:
            words = set()
            for _, _, arg in conversions(f.body, base_converters()):
                words |= set(re.findall(r'[A-Za-z_]\w*', arg))
            changed = True
            while changed:
                changed = False
                for lm in re.finditer(r'\b(?:let|var)\s+(\w+)\s*(?::[^=\n]*)?=\s*([^\n;]*)', f.body):
                    if lm.group(1) in words:
                        new = set(re.findall(r'[A-Za-z_]\w*', lm.group(2))) - words
                        if new:
                            words |= new
                            changed = True
            conv_words |= words
    for p in views:
        text = view_text[p]
        for fm in re.finditer(r'^[ \t]*(?:@\w+(?:\([^)]*\))?[ \t]+)*(?:(?:public|internal|fileprivate|private)(?:\(set\))?[ \t]+)*(?:let|var)[ \t]+(\w+)[ \t]*:[ \t]*'
                              r'(UInt|Int|UInt32|Int32|UInt64|Int64|Unsafe\w*Pointer(?:<[^>]*>)?)\??\s*$',
                              text, re.M):
            name = fm.group(1)
            if fm.group(2).startswith('Unsafe') or name in conv_words:
                address_fields.add(name)

    # Converters: the base conversions, then (to a fixpoint) every view function that converts one of its parameters
    # (a call of an @safe one converts nothing its caller must answer for).
    convs = base_converters()
    # An @unsafe view function visible outside its file (a register write, a record access) takes its address-width
    # parameters on trust, so a view function that passes one of its own parameters on to it (anywhere in the
    # argument) converts that parameter too. (A private @unsafe helper that converts nothing, such as IPIntStack.slot,
    # adds an index to a base its view owns: the offset contract above.)
    for f in view_funcs:
        if f.unsafe and not f.private:
            positions = set(k for k, (_, name) in enumerate(f.plist) if name in f.params)
            if positions:
                convs += [Converter(pat, f.plist, positions) for pat in call_patterns(f, True)]
    converters = {}
    changed = True
    while changed:
        changed = False
        for f in view_funcs:
            if id(f) in converters:
                continue
            hits = converted_params(f, convs, address_fields)
            if hits:
                converters[id(f)] = hits
                if not f.safe:
                    convs += converters_of(f, hits)
                changed = True

    errors = []
    for f in view_funcs:
        if id(f) not in converters or f.private or f.unsafe or f.safe:
            continue
        errors.append('%s:%d: %s  [%s]' % (f.path, f.line, f.text[:120], ', '.join(sorted(converters[id(f)]))))
    # A register write: the stack, frame and instance registers are what the views' own reads (IPIntStack(),
    # IPIntInstance(), the frame) trust, and the link register is a return address. A view function visible outside
    # its file that writes one says which it is: @unsafe (it writes what it is given) or @safe (it writes a value it
    # read from interpreter state itself, the comment above it says which).
    # Writing one includes calling a function that does (IPIntRegs.setSP, IPIntStack.drop, ...), to a fixpoint.
    reg_setters = []
    changed = True
    while changed:
        changed = False
        pats = [pat for g in reg_setters for pat in call_patterns(g, True)]
        for g in view_funcs:
            if g not in reg_setters and (REG_WRITE.search(g.body) or any(re.search(pat, g.body) for pat in pats)):
                reg_setters.append(g)
                changed = True
    for f in reg_setters:
        if not (f.private or f.unsafe or f.safe):
            errors.append('%s:%d: %s  [writes a register]' % (f.path, f.line, f.text[:120]))

    # Rule 5: a write of the caller's value. A view function visible outside its file that stores one of its integer
    # parameters (or a local computed from one) into memory, as the value written, says what the slot is: @unsafe if
    # a view, the asm or C++ reads that slot as an address, a bound, a code pointer or a structure (a frame record,
    # a CodeBlock or callee slot, a butterfly, a length), @safe if it holds a plain value (a JSValue, a counter, a
    # Wasm value) that nothing reads that way without `unsafe`. The views' reads trust the slots they read, so an
    # unmarked write is how a safe call launders an integer into one of them.
    # A private, unmarked helper that stores its parameter (MetadataEntry.setU32) is a store too: a visible function
    # passing its own parameter to the stored position writes the caller's value as surely (to a fixpoint).
    helper_writes = {}
    changed = True
    while changed:
        changed = False
        hconvs = []
        for g in view_funcs:
            if id(g) in helper_writes and g.private and not (g.unsafe or g.safe):
                positions = set(k for k, (_, n) in enumerate(g.plist) if n in helper_writes[id(g)])
                hconvs += [Converter(pat, g.plist, positions) for pat in call_patterns(g, True)] if positions else []
        for f in view_funcs:
            if not f.params:
                continue
            tainted = tainted_locals(f, f.params)
            hits = writes_of(f, tainted) | (set().union(*[names(a) for _, _, a in conversions(f.body, hconvs)]) & tainted)
            if hits - helper_writes.get(id(f), set()):
                helper_writes[id(f)] = helper_writes.get(id(f), set()) | hits
                changed = True
    for f in view_funcs:
        if f.private or f.unsafe or f.safe or not f.params:
            continue
        hits = helper_writes.get(id(f), set())
        if hits:
            errors.append('%s:%d: %s  [stores %s]' % (f.path, f.line, f.text[:120], ', '.join(sorted(hits))))

    # Rule 5b: a register write of the caller's value is never @safe, except an IPIntStack SP-upward drop that
    # bounds the new SP against IPIntRegs.fp() (subtracting IPINT_CALLEE_SAVE_SPACE_STACK_ALIGNED or
    # IPINT_LOCALS_BASE_OFFSET) and traps via Builtin.int_trap() (so repeated calls cannot move SP above the frame's
    # callee-save floor). Any other view function visible outside its file whose parameter (or a local computed from
    # one) reaches a register write (an @unsafe register setter of the views, or Builtin.write*) is @unsafe: a check
    # of one call does not bound repeated calls.
    sp_fp_bounded = re.compile(
        r'\bIPIntRegs\.fp\s*\(\s*\)\s*&-\s*UInt\s*\(\s*bitPattern\s*:\s*'
        r'(?:IPINT_CALLEE_SAVE_SPACE_STACK_ALIGNED|IPINT_LOCALS_BASE_OFFSET)\s*\)'
    )
    reg_convs = [(g, Converter(pat, g.plist, set(range(len(g.plist))))) for g in reg_setters if g.unsafe and g.plist
                 for pat in call_patterns(g, True)]
    for f in view_funcs:
        if f.private or f.unsafe or not f.params:
            continue
        tainted = tainted_locals(f, f.params)
        fp_checked_sp = (f.safe and f.owner == 'IPIntStack'
                         and bool(sp_fp_bounded.search(f.body))
                         and bool(re.search(r'\bBuiltin\.int_trap\s*\(\s*\)', f.body))
                         and bool(re.search(r'>\s*(?:maxOldSP|fpLimit)\b', f.body)))
        hits = set()
        for g, conv in reg_convs:
            if fp_checked_sp and g.owner == 'IPIntRegs' and g.name == 'setSP':
                continue
            hits |= set().union(*[names(arg) for _, _, arg in conversions(f.body, [conv])]) & tainted
        for rm in REG_WRITE.finditer(f.body):
            hits |= names(balanced(f.body, f.body.index('(', rm.start()))) & tainted
        if hits:
            errors.append('%s:%d: %s  [writes a register from %s: @unsafe, not @safe]'
                          % (f.path, f.line, f.text[:120], ', '.join(sorted(hits))))
    # Rule 6: a trusted read of an untrusted word. A writable frame slot holds whatever FrameSpan.write last stored
    # there and a value-stack slot whatever a push stored, so a view function visible outside its file that makes a
    # view, a TailPtr, a code pointer or a span of a word it reads from either (FrameSpan.read / value / operand,
    # thisValue, argumentValue, an IPIntStack slot) is @unsafe, not @safe. Header/callee-save slots [-4, 5) are
    # excluded by FrameSpan.write and written only by @unsafe setters / prologues / typed storeCalleeSaves.
    view_ctor = re.compile(r'(?<![\w.])(' + '|'.join(sorted(view_types | {'TailPtr'})) + r')(?:\s*\.\s*\w+)?\s*\(|'
                           + SPAN_CONV.replace('(?:Mutable)?(?:Raw)?Span', '((?:Mutable)?(?:Raw)?Span)'))
    for f in view_funcs:
        if f.private or f.unsafe:
            continue
        extra_fw = CALLEE_HEADER_DOTTED if f.owner == 'CallFrame' else CALLEE_HEADER_WORDS
        words = set()  # locals holding a frame or stack word, or a span over such words
        changed = True
        while changed:
            changed = False
            for lm in re.finditer(r'\b(?:let|var)\s+(\w+)\s*(?::[^=\n]*)?=\s*([^\n;]*)', f.body):
                if lm.group(1) not in words and (FRAME_WORDS.search(lm.group(2)) or extra_fw.search(lm.group(2)) or names(lm.group(2)) & words):
                    words.add(lm.group(1))
                    changed = True
        for vm in view_ctor.finditer(f.body):
            arg = balanced(f.body, f.body.index('(', vm.start()))
            if FRAME_WORDS.search(arg) or extra_fw.search(arg) or set(re.findall(r'[A-Za-z_]\w*', arg)) & words:
                errors.append('%s:%d: %s  [makes %s of a frame or stack word: @unsafe]'
                              % (f.path, f.line, f.text[:120], vm.group(1) or vm.group(2)))
                break

    # Rule 6b: a cell made of a heap word is a stated claim. JSCellView(address:) takes a word as a cell without the
    # tag check (it is fileprivate); every function in a view file that applies it to anything but a view's own
    # `raw` says what the word is: @unsafe if a safe view setter can store a JSValue in that slot (a property, an
    # internal field, a JSWrapperObject's value: setInternalField(0, _) on a StringObject writes its value slot, so
    # stringObjectValue would turn any JSValue into a cell), @safe if only C++ or an @unsafe view function writes it
    # (the comment names the field). Private functions too: a helper's cell flows to its callers unmarked.
    for f in view_funcs:
        if f.unsafe or f.safe or f.is_init and f.owner == 'JSCellView':
            continue
        for cm in re.finditer(r'(?<![\w.])JSCellView\s*\(\s*address\s*:', f.body):
            arg = balanced(f.body, f.body.index('(', cm.start())).split(':', 1)[1].strip()
            if arg not in ('raw', 'self.raw'):
                errors.append('%s:%d: %s  [makes a JSCellView of the word `%s` without the tag check: @unsafe if a safe '
                              'setter can write that slot, @safe naming the C++-only field]' % (f.path, f.line, f.text[:120], arg[:60]))
                break
    # Rule 6c: a parameter that selects whether a word is dereferenced is never @safe. A function whose parameter (or
    # a local computed from one) appears in the condition of an `if` / `guard` / `switch` or a ternary whose arm loads
    # a pointer from memory and uses it (IPIntInstance.globalPtr: `bindingMode == 0 ? slot : slot.load(as:
    # UnsafeMutableRawPointer.self)`) reads or writes at whatever the slot holds when the caller picks the mode, and a
    # safe write of the slot in the other mode puts any integer there. Such a function, and every view function that
    # passes its own parameter on to that position (to a fixpoint), is @unsafe if visible outside its file.
    ptr_load = re.compile(r'\.load\w*\s*\([^\n]*as\s*:\s*(?:Unsafe\w*Pointer|UInt)\b[^\n]*\)|\.load\w*\s*\([^\n]*as\s*:\s*Unsafe')
    def selectors(f):
        out = set()
        tainted = tainted_locals(f, f.params | set(n for _, n in f.plist))
        body = f.body
        for lm in re.finditer(r'[^\n]*\?\s[^\n]*:[^\n]*', body):  # a ternary on one line
            line = lm.group(0)
            q = re.search(r'(?<![?.])\?\s', line)
            if q and ptr_load.search(line[q.end():]):
                out |= names(line[:q.start()]) & tainted
        for km in re.finditer(r'\b(?:if|guard|switch|while)\b([^{\n]*)\{', body):
            block = balanced(body.replace('{', '(').replace('}', ')'), km.end() - 1)
            if ptr_load.search(block):
                out |= names(km.group(1)) & tainted
        return out
    sel = {}
    for f in view_funcs:
        hit = selectors(f)
        if hit:
            sel[id(f)] = hit
    changed = True
    while changed:
        changed = False
        sel_convs = []
        for g in view_funcs:
            if id(g) in sel:
                positions = set(k for k, (_, n) in enumerate(g.plist) if n in sel[id(g)])
                if positions:
                    sel_convs += [Converter(pat, g.plist, positions) for pat in call_patterns(g, True)]
        for f in view_funcs:
            tainted = tainted_locals(f, f.params | set(n for _, n in f.plist))
            hit = set().union(*[names(a) for _, _, a in conversions(f.body, sel_convs)]) & tainted
            if hit - sel.get(id(f), set()):
                sel[id(f)] = sel.get(id(f), set()) | hit
                changed = True
    for f in view_funcs:
        if id(f) in sel and not f.private and not f.unsafe:
            errors.append('%s:%d: %s  [parameter %s selects whether a word is dereferenced: @unsafe, not @safe]'
                          % (f.path, f.line, f.text[:120], ', '.join(sorted(sel[id(f)]))))

    # A view struct visible outside its file with stored properties and no init of its own: its implicit memberwise
    # init is internal, so any file can make one holding any address, offset or length (a private / fileprivate stored
    # property makes that init private / fileprivate too).
    for p in views:
        for sm in re.finditer(r'^((?:@\w+(?:\([^)]*\))?[ \t]+)*)((?:(?:fileprivate|private|public|internal)[ \t]+)?)struct[ \t]+(\w+)[^{]*\{', view_text[p], re.M):
            if re.search(r'\b(fileprivate|private)\b', sm.group(2) or ''):
                continue
            name = sm.group(3)
            body = balanced(view_text[p].replace('{', '(').replace('}', ')'), sm.end() - 1)
            top = body
            while re.search(r'\([^()]*\)', top):
                top = re.sub(r'\([^()]*\)', '', top)
            fields = re.findall(r'^[ \t]*(?:@\w+(?:\([^)]*\))?[ \t]+)*((?:(?:public|internal|fileprivate|private)(?:\(set\))?[ \t]+)*)(?:let|var)[ \t]+(\w+)[ \t]*:[^=\n]*$', top, re.M)
            if not fields:
                continue
            has_init = re.search(r'\binit\b', body) or re.search(r'extension\s+' + name + r'\b[^{]*\{[^}]*\binit\b', view_text[p])
            if not has_init:
                line = view_text[p][:sm.start()].count('\n') + 1
                errors.append('%s:%d: struct %s: stored properties and an implicit memberwise init (declare its inits, '
                              'fileprivate or @unsafe)' % (p, line, name))
    # Rule 1b: every instance stored property of a struct in a view file is immutable (`let`) or has a private /
    # fileprivate setter (a `public var` or bare `var` can be assigned directly).
    for p in views:
        for line_no, name, prop, decl, ptype in stored_properties(view_text[p]):
            is_let = bool(re.search(r'\blet\b', decl))
            has_priv = bool(re.search(r'\b(?:private|fileprivate)\b', decl))
            if not is_let and not has_priv:
                errors.append('%s:%d: struct %s: stored property `%s` that another file can assign (an initializer in an '
                              'extension can set it directly): make it let, private, fileprivate or fileprivate(set) var'
                              % (p, line_no, name, prop))
            # Rule 1c: a stored pointer is not readable outside the view module either (must not be `public`, and if
            # `var` must be private or fileprivate outright).
            elif (re.search(r'\b(?:Unsafe\w*Pointer|Builtin\.RawPointer|OpaquePointer)\b', ptype)
                  and (re.search(r'\bpublic\b', decl)
                       or (not is_let and not re.search(r'\b(?:private|fileprivate)\b(?!\s*\(set\))', decl)))):
                errors.append('%s:%d: struct %s: stored pointer `%s` readable outside the view module: keep it '
                              'internal/private/fileprivate (never public)' % (p, line_no, name, prop))
    if errors:
        print('refusing: a view function that is neither @unsafe nor @safe turns an address-width parameter into a pointer '
              'or a code pointer (mark it @unsafe so its callers write `unsafe`, make it private, or give the parameter '
              'a type that carries the proof and mark it @safe):')
        print('\n'.join(errors))

    # Rules 2 to 4.
    unsafe_funcs = [f for p in views for f in parsed[p][1] if f.unsafe and not f.private]
    view_unsafe_pats = [pat for f in unsafe_funcs for pat in call_patterns(f)]
    # @unsafe computed properties (CallFrame.codeBlockView, calleeCell, the frame-record reads): a use is `.name`.
    view_unsafe_pats += [r'\.' + m.group(1) + r'\b(?!\s*\()' for p in views for m in re.finditer(
        r'^[ \t]*@unsafe\s+(?:@\w+(?:\([^)]*\))?\s+)*(?:(?:public|static|internal)\s+)*var\s+(\w+)\s*:[^={\n]*\{',
        view_text[p], re.M)]
    errors2, errors3, errors4, errors7 = [], [], [], []
    all_text = {q: re.sub(r'"(?:[^"\\\n]|\\.)*"', '""', '\n'.join(code_of(l) for l in parsed[q][0])) for q in views + others}
    # 7d. An entry point is exempt from rule 4 because only the asm, a dispatch table, C++ or a `become` (a handler's
    # tail call, whose register arguments are in the trust model) enters it. An ordinary call from Swift would make it
    # a helper with an exemption: the call is refused, in every file.
    entry_names = sorted(set(f.name for q in others for f in parsed[q][1] if f.entry and re.match(r'[A-Za-z_]', f.name)))
    if entry_names:
        entry_call = re.compile(r'(?<![\w.])(' + '|'.join(map(re.escape, entry_names)) + r')\s*\(')
        for q in views + others:
            for cm in entry_call.finditer(all_text[q]):
                if re.search(r'\b(?:become|func)\s+$', all_text[q][max(0, cm.start() - 16):cm.start()]):
                    continue
                n = all_text[q].count('\n', 0, cm.start())
                errors7.append('%s:%d: [an ordinary call of the entry point %s (only `become`, the asm, a table or C++ '
                               'enter one)] %s' % (q, n + 1, cm.group(1), parsed[q][0][n].strip()[:100]))
    for p in others:
        lines, funcs = parsed[p]
        text_cf = all_text[p]
        # Rule 7: what strict memory safety does not model, outside the view files.
        # 7a. A body-less @_silgen_name / @_extern declaration binds any symbol to a Swift signature of the author's
        # choosing (`@_silgen_name("memcpy") func f(_ d: UInt, _ s: UInt, _ n: Int) -> UInt`), callable with plain
        # integers and no `unsafe`; the declarations the interpreter needs (the asm handback, the return stubs, the asm
        # IPInt entries) are in the view files. @_extern is refused outright, and @_silgen_name / @_cdecl only define an
        # entry point: a body, and a symbol of the asm / dispatch-table / C++ entry namespace (ENTRY_SYMBOL).
        defined = set().union(set(), *[f.attr_lines for f in funcs if f.symbol and not f.bodyless])
        for n, line in enumerate(lines):
            c = code_of(line)
            if re.search(r'@_extern\b', c) or re.search(r'@_silgen_name\b', c) and n not in defined:
                errors7.append('%s:%d: [a body-less @_silgen_name / @_extern declaration outside the view files: it binds '
                               'a symbol to any signature] %s' % (p, n + 1, line.strip()[:120]))
        for f in funcs:
            if f.symbol and not f.bodyless and not f.entry:
                errors7.append('%s:%d: [@_silgen_name / @_cdecl("%s") is not an entry symbol (ENTRY_SYMBOL): a helper '
                               'given one would be exempt from rule 4 as an entry point] %s' % (p, f.line, f.symbol, f.text[:100]))
        # 7b. @safe is the views' claim, checked against their rules; outside them it would only exempt a wrapper.
        for n, line in enumerate(lines):
            if re.search(r'@safe\b', code_of(line)):
                errors7.append('%s:%d: [@safe outside the view files] %s' % (p, n + 1, line.strip()[:120]))
        # 7c. A closure is not parsed as a function (rule 4 does not see its parameters): `let p = { (a: UInt) in unsafe
        # IPIntRecord.load(a) }` would cover every later call `p(x)` with one `unsafe`. Outside the view files an
        # `unsafe` is not written inside a closure.
        seen = set()
        for start, end in closure_ranges(text_cf):
            for um in re.finditer(r'(?<![@\w])unsafe\b', text_cf[start:end]):
                n = text_cf.count('\n', 0, start + um.start())
                if n not in seen:
                    seen.add(n)
                    errors7.append('%s:%d: [`unsafe` inside a closure outside the view files] %s' % (p, n + 1, lines[n].strip()[:120]))
        for n, line in enumerate(lines):
            op = raw_op(code_of(line))
            if op:
                errors3.append('%s:%d: [%s] %s' % (p, n + 1, op, line.strip()[:140]))
        for f in funcs:
            if f.is_init and f.owner in view_types:
                errors3.append('%s:%d: [init in an extension of view type %s] %s' % (p, f.line, f.owner, f.text[:120]))
        module_unsafe = [g for q in others for g in parsed[q][1] if g.unsafe and (q == p or not g.private)]
        pats = view_unsafe_pats + [pat for g in module_unsafe for pat in call_patterns(g)]
        # A reference to an @unsafe function of the file as a value (a local function passed in place of a closure,
        # `element: argument`): the compiler asks for `unsafe` there too.
        pats += [r'(?<![\w.])' + re.escape(g.name) + r'\b(?!\s*\()' for g in module_unsafe
                 if q_is_local(g, p) and not g.is_init and re.match(r'[A-Za-z_]', g.name)]
        for n, line in enumerate(lines):
            c = code_of(line)
            stripped = re.sub(r'@unsafe\b', '', c)
            if not re.search(r'\bunsafe\b', stripped):
                continue
            # The statement the `unsafe` covers: continue onto the next lines while parentheses are open.
            k = n
            while stripped.count('(') > stripped.count(')') and k + 1 < len(lines):
                k += 1
                stripped += ' ' + code_of(lines[k])
            if raw_op(stripped) or not any(re.search(pat, stripped) for pat in pats):
                errors2.append('%s:%d: %s' % (p, n + 1, line.strip()[:140]))
        # The address parameters of each @unsafe callee: a view converter's converted ones; for another @unsafe
        # function, those it passes on to an @unsafe callee's address parameters (to a fixpoint), else all of them.
        # Every parameter of an @unsafe callee is taken on trust (an address, or a mask / count / base the callee's
        # check relies on), so passing one of the caller's own address-width parameters to any of them counts.
        unsafe_convs = [Converter(pat, f.plist, set(range(len(f.plist))))
                        for f in unsafe_funcs + module_unsafe if f.plist for pat in call_patterns(f, True)]
        # An entry point is exempt (its parameters are registers the asm, a table or C++ set); nothing else is, a
        # function given another @_silgen_name / @_cdecl symbol (refused by rule 7a), a computed property or a method
        # of an integer extension (`self`) included. @safe is refused outside the views (rule 7b), so it exempts
        # nothing here either.
        for f in funcs:
            if f.entry or f.unsafe or not f.params:
                continue
            tainted = tainted_locals(f, f.params)
            hits = set().union(*[names(arg) for _, _, arg in conversions(f.body, unsafe_convs)]) & tainted
            if hits:
                errors4.append('%s:%d: %s  [%s]' % (p, f.line, f.text[:120], ', '.join(sorted(hits))))
    if errors2:
        print('refusing: `unsafe` outside the view files that does not call an @unsafe primitive (or names a raw '
              'pointer operation itself):')
        print('\n'.join(errors2))
    if errors3:
        print('refusing: a raw pointer operation outside the view files (add or use a view primitive):')
        print('\n'.join(errors3))
    if errors4:
        print('refusing: a function outside the view files passes its own address-width parameter to an @unsafe '
              'function without being @unsafe itself:')
        print('\n'.join(errors4))
    if errors7:
        print('refusing: outside the view files, a construct strict memory safety does not model (a body-less '
              '@_silgen_name / @_extern, an entry attribute on a non-entry symbol, @safe, `unsafe` in a closure):')
        print('\n'.join(errors7))
    if errors or errors2 or errors3 or errors4 or errors7:
        return 3
    marked = [f for f in view_funcs if (id(f) in converters or f in reg_setters) and not f.private]
    safe = sorted(set((f.owner + '.' if f.owner else '') + f.name for f in marked if f.safe))
    print('unsafe boundary: %d view primitives convert an address parameter or write a register: %d @unsafe, %d @safe (%s)' % (
        len(marked), sum(1 for f in marked if f.unsafe), len(safe), ', '.join(safe)))
    writers = [f for f in view_funcs if not f.private and f.params and helper_writes.get(id(f))]
    print('unsafe boundary: %d view functions store a caller\'s value: %d @unsafe, %d @safe' % (
        len(writers), sum(1 for f in writers if f.unsafe), sum(1 for f in writers if f.safe)))
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
