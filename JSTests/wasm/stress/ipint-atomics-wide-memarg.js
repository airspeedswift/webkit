//@ skip if $addressBits <= 32
//@ runDefaultWasm()
//@ runDefaultWasm("--useWasmFastMemory=0")
//@ runDefaultWasm("--useWasmIPInt=1", "--useBBQJIT=0", "--useOMGJIT=0")
//@ runDefaultWasm("--useWasmIPInt=1", "--useBBQJIT=0", "--useOMGJIT=0", "--useWasmFastMemory=0")

// Wasm atomic loads, stores, read-modify-writes and compare-exchanges in every form the IPInt's one-byte fast path does
// not take, which it handles in a slow path: memargs that need more than one byte (offsets of 128 and up, a padded
// flags field, an explicit memory index, padded or not), another memory (32- or 64-bit, next to a memory of the other
// kind and size), a 64-bit memory, an overlong sub-opcode; on shared and non-shared memories; and the traps: a
// misaligned effective address (an unaligned-access trap, before any access), the end past the memory, the address
// plus the offset wrapping around in 32 or in 64 bits, a 64-bit address or offset of 2^32 and more that only fits if
// truncated, past the memory's current size, after a grow. Every atomic memory instruction at every width, and the
// fast path's one-byte offsets too. A misaligned access past the end may trap either way. The run lines pin the IPInt
// (no tier-up) and cover the fast-memory and bounds-checked modes on their own.

function leb(n) {
    const out = [];
    n = BigInt(n);
    do {
        let b = Number(n & 0x7fn);
        n >>= 7n;
        if (n !== 0n)
            b |= 0x80;
        out.push(b);
    } while (n !== 0n);
    return out;
}
function vec(items) { return [...leb(items.length), ...items.flat()]; }
function section(id, bytes) { return [id, ...leb(bytes.length), ...bytes]; }
function str(s) { return vec([...s].map(c => c.charCodeAt(0))); }

const I32 = 0x7f, I64 = 0x7e;

// [name, sub-opcode, access width in bytes, value type, kind, read-modify-write function]
const ops = [];
{
    const loads = [["i32_atomic_load", 0x10, 4, I32], ["i64_atomic_load", 0x11, 8, I64], ["i32_atomic_load8_u", 0x12, 1, I32],
        ["i32_atomic_load16_u", 0x13, 2, I32], ["i64_atomic_load8_u", 0x14, 1, I64], ["i64_atomic_load16_u", 0x15, 2, I64],
        ["i64_atomic_load32_u", 0x16, 4, I64]];
    for (const [name, code, width, type] of loads) {
        ops.push([name, code, width, type, "load"]);
        ops.push([name.replace("load", "store"), code + 7, width, type, "store"]);
    }
    const rmws = [["add", (a, b) => a + b], ["sub", (a, b) => a - b], ["and", (a, b) => a & b], ["or", (a, b) => a | b],
        ["xor", (a, b) => a ^ b], ["xchg", (a, b) => b], ["cmpxchg", null]];
    const shapes = [["i32_atomic_rmw_", 4, I32], ["i64_atomic_rmw_", 8, I64], ["i32_atomic_rmw8_", 1, I32],
        ["i32_atomic_rmw16_", 2, I32], ["i64_atomic_rmw8_", 1, I64], ["i64_atomic_rmw16_", 2, I64], ["i64_atomic_rmw32_", 4, I64]];
    rmws.forEach(([op, fn], i) => {
        shapes.forEach(([prefix, width, type], j) => {
            const name = prefix + op + (j >= 2 ? "_u" : "");
            ops.push([name, 0x1e + i * 7 + j, width, type, fn ? "rmw" : "cmpxchg", fn]);
        });
    });
}

// A memarg form: the offset (a BigInt for the 64-bit offsets of 2^32 and more), the memory (an explicit index sets
// flags bit 6), a two-byte flags field, a two-byte memory index, a two-byte sub-opcode.
function memargBytes(op, form) {
    const flags = Math.log2(op[2]) | (form.memory !== undefined ? 0x40 : 0);
    const out = form.padFlags ? [flags | 0x80, 0x00] : [flags];
    if (form.memory !== undefined)
        out.push(...(form.padMemory ? [form.memory | 0x80, 0x00] : leb(form.memory)));
    out.push(...leb(form.offset));
    return out;
}
function atomicOp(code, form) { return form.longOp ? [0xfe, code | 0x80, 0x00] : [0xfe, ...leb(code)]; }

function limits(m) {
    // flags: bit 0 a maximum, bit 1 shared, bit 2 64-bit
    const flags = (m.shared ? 3 : 0) | (m.is64 ? 4 : 0);
    return [flags, ...leb(m.pages), ...(m.shared ? leb(m.maximum) : [])];
}

function build(memories, forms, extras = []) {
    const types = [], funcs = [], exports = [], bodies = [], fns = [];
    function typeIndex(params, results) {
        const t = [0x60, ...vec(params), ...vec(results)];
        const key = t.join(",");
        let i = types.findIndex(x => x.join(",") === key);
        if (i < 0) { types.push(t); i = types.length - 1; }
        return i;
    }
    function add(name, params, results, body, info) {
        funcs.push(typeIndex(params, results));
        exports.push([name, funcs.length - 1]);
        bodies.push(body);
        if (info)
            fns.push({ name, ...info });
    }
    for (const form of forms) {
        const is64 = memories[form.memory ?? 0].is64;
        const A = is64 ? I64 : I32;
        for (const op of ops) {
            const [name, code, , type, kind] = op;
            const access = [...atomicOp(code, form), ...memargBytes(op, form)];
            const params = { load: [A], store: [A, type], rmw: [A, type], cmpxchg: [A, type, type] }[kind];
            const results = kind === "store" ? [] : [type];
            const body = [0x00, ...params.flatMap((_, i) => [0x20, i]), ...access, 0x0b];
            add(`${name}_${form.name}`, params, results, body, { op, form, is64 });
        }
    }
    for (const x of extras)
        add(x.name, x.params, x.results, x.body);
    const bytes = [0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00,
        ...section(1, vec(types)),
        ...section(3, vec(funcs.map(t => leb(t)))),
        ...section(5, vec(memories.map(limits))),
        ...section(7, vec([...exports.map(([n, i]) => [...str(n), 0x00, ...leb(i)]),
            ...memories.map((m, i) => [...str(`memory${i}`), 0x02, ...leb(i)])])),
        ...section(10, vec(bodies.map(b => [...leb(b.length), ...b]))),
    ];
    const instance = new WebAssembly.Instance(new WebAssembly.Module(new Uint8Array(bytes)));
    return { exports: instance.exports, fns };
}

const OOB = "Out of bounds memory access", UNALIGNED = "Unaligned memory access";
function shouldTrap(f, what, kinds) {
    let threw = null;
    try { f(); } catch (error) { threw = error; }
    if (!(threw instanceof WebAssembly.RuntimeError) || !kinds.some(k => String(threw).includes(k)))
        throw new Error(`${what}: expected a trap (${kinds.join(" or ")}), got ${threw}`);
}

// The values passed in: wider than every access, so the truncation to the access width is checked too.
const V64 = 0x8a7b6c5d4e3f2a19n, E64 = 0x0123456789abcdefn;
function argValue(op, v) { return op[3] === I64 ? BigInt.asIntN(64, v) : Number(BigInt.asIntN(32, v)); }
function readLE(mem, p, width) {
    let v = 0n;
    for (let i = width - 1; i >= 0; --i)
        v = (v << 8n) | BigInt(mem[p + i]);
    return v;
}
function writeLE(mem, p, width, v) {
    for (let i = 0; i < width; ++i)
        mem[p + i] = Number((v >> BigInt(8 * i)) & 0xffn);
}
function resultBits(op, r) { return op[3] === I64 ? BigInt.asUintN(64, r) : BigInt.asUintN(32, BigInt(r)); }
// The address nearest above `address` whose effective address is aligned, so that a trap past the end is an
// out-of-bounds one (a misaligned access past the end may trap either way).
function alignUp(fn, address) {
    const width = BigInt(fn.op[2]);
    const p = BigInt(address) + BigInt(fn.form.offset);
    const fix = (width - p % width) % width;
    return typeof address === "bigint" ? BigInt(address) + fix : address + Number(fix);
}
function addressArg(fn, address) { return fn.is64 ? BigInt.asIntN(64, BigInt(address)) : Number(BigInt.asIntN(32, BigInt(address))); }

function call(e, fn, address, expected) {
    const f = e[fn.name];
    const a = addressArg(fn, address);
    const op = fn.op;
    switch (op[4]) {
    case "load": return () => f(a);
    case "store":
    case "rmw": return () => f(a, argValue(op, V64));
    case "cmpxchg": return () => f(a, argValue(op, expected ?? E64), argValue(op, V64));
    }
}

function runOne(e, fn, mem, address, what, round) {
    const op = fn.op;
    const [, , width, , kind, rmw] = op;
    const p = Number(address) + Number(fn.form.offset);
    const mask = (1n << BigInt(8 * width)) - 1n;
    const old = readLE(mem, p, width);
    const saved = [...mem.slice(p, p + width)];
    const before = p > 0 ? mem[p - 1] : undefined;
    const after = p + width < mem.length ? mem[p + width] : undefined;
    let expectedMemory = old, expectedResult = old;
    let expected;
    if (kind === "store")
        expectedMemory = V64 & mask;
    else if (kind === "rmw")
        expectedMemory = BigInt.asUintN(8 * width, rmw(old, V64 & mask));
    else if (kind === "cmpxchg") {
        // Every other round the expected value matches (in the access width only: the bits above must not matter).
        const match = round % 2 === 0;
        expected = match ? (E64 & ~mask) | old : old ^ 1n;
        expectedMemory = match ? V64 & mask : old;
    }
    const r = call(e, fn, address, expected)();
    if (kind !== "store" && resultBits(op, r) !== expectedResult)
        throw new Error(`${what}: returned ${resultBits(op, r)}, expected ${expectedResult}`);
    const now = readLE(mem, p, width);
    if (now !== expectedMemory)
        throw new Error(`${what}: memory is ${now}, expected ${expectedMemory}`);
    if (before !== undefined && mem[p - 1] !== before)
        throw new Error(`${what}: wrote the byte before the access`);
    if (after !== undefined && mem[p + width] !== after)
        throw new Error(`${what}: wrote the byte after the access`);
    mem.set(saved, p);
}

function exercise(e, fns, memoryOf, iterations) {
    for (let iteration = 0; iteration < iterations; ++iteration) {
        for (const fn of fns) {
            const mem = new Uint8Array(memoryOf(fn).buffer);
            const size = mem.length;
            const width = fn.op[2];
            const offset = Number(fn.form.offset);
            // Effective addresses aligned to the access width: the first at or after the offset, a few more, the last.
            const first = Math.ceil(offset / width) * width;
            const lastP = size - width;
            const ps = [first, first + width, first + width * (1 + iteration % 16), lastP];
            for (const p of ps)
                runOne(e, fn, mem, p - offset, `${fn.name} at ${p - offset}`, iteration);
            const head = [...mem.slice(0, 256)];
            const tail = [...mem.slice(size - 64)];
            if (width > 1) {
                for (const misalign of [1, width - 1]) {
                    shouldTrap(call(e, fn, first + misalign - offset), `${fn.name} misaligned by ${misalign}`, [UNALIGNED]);
                    shouldTrap(call(e, fn, lastP - width + misalign - offset), `${fn.name} misaligned by ${misalign} at the end`, [UNALIGNED]);
                }
                // Misaligned and past the end: either trap.
                shouldTrap(call(e, fn, lastP + 1 - offset), `${fn.name} misaligned one past the end`, [OOB, UNALIGNED]);
            }
            shouldTrap(call(e, fn, size - offset), `${fn.name} one past the end`, [OOB]);
            shouldTrap(call(e, fn, size + 4096 - offset), `${fn.name} a page past the end`, [OOB]);
            shouldTrap(call(e, fn, -1), `${fn.name} at address -1`, width > 1 ? [OOB, UNALIGNED] : [OOB]);
            if (!fn.is64) {
                // The address plus the offset is past 2^32: in bounds only if the sum wraps around in 32 bits.
                const target = Math.min(width, Math.floor((offset - 1) / width) * width);
                if (target >= 0 && offset > 0)
                    shouldTrap(call(e, fn, 2 ** 32 - offset + target), `${fn.name} sum wrapping 32 bits to ${target}`, [OOB]);
            } else {
                // The address plus the offset wraps around to 0; the start does not wrap but the end does.
                shouldTrap(call(e, fn, (1n << 64n) - BigInt(offset)), `${fn.name} start wrapping to 0`, [OOB]);
                shouldTrap(call(e, fn, (1n << 64n) - BigInt(offset) - BigInt(width)), `${fn.name} end at 2^64 - 1`, [OOB]);
            }
            checkBytes([...mem.slice(0, 256)], head, `${fn.name}: a trapping access wrote memory`);
            checkBytes([...mem.slice(size - 64)], tail, `${fn.name}: a trapping access wrote memory`);
        }
    }
}
function checkBytes(actual, expected, what) {
    for (let i = 0; i < expected.length; ++i) {
        if (actual[i] !== expected[i])
            throw new Error(`${what}: byte ${i} is ${actual[i]}, expected ${expected[i]}`);
    }
}

// A seed per memory, so that an access to the wrong memory reads different bytes.
function fill(memory, seed = 0) {
    const mem = new Uint8Array(memory.buffer);
    for (let i = 0; i < mem.length; ++i)
        mem[i] = (i * 131 + 7 + seed) & 0xff;
}

// The slow handlers first (the negative control's first check), then the fast path's one-byte offsets.
const forms = [
    { name: "o128", offset: 128 },
    { name: "o127", offset: 127 },
    { name: "o1000", offset: 1000 },
    { name: "o70000", offset: 70000 },
    { name: "padded", offset: 5, padFlags: true },
    { name: "mem0", offset: 9, memory: 0 },
    { name: "longop", offset: 3, longOp: true },
    { name: "longop200", offset: 200, longOp: true },
    { name: "o0", offset: 0 },
    { name: "o3", offset: 3 },
    { name: "o64", offset: 64 },
];

// memory.atomic.notify, wait32, wait64 and atomic.fence, each also with an overlong sub-opcode (the asm 0xFE slot's
// path to the Swift handlers). Notify with no waiters returns 0; a wait whose expected value differs returns 1
// ("not-equal"), one that matches with a zero timeout returns 2 ("timed-out").
function waitNotifyExtras(A) {
    const out = [];
    for (const long of [false, true]) {
        const sfx = long ? "_long" : "";
        const op = code => long ? [0xfe, code | 0x80, 0x00] : [0xfe, code];
        out.push({ name: "notify" + sfx, params: [A, I32], results: [I32], body: [0x00, 0x20, 0x00, 0x20, 0x01, ...op(0x00), 0x02, 0x08, 0x0b] });
        out.push({ name: "wait32" + sfx, params: [A, I32, I64], results: [I32], body: [0x00, 0x20, 0x00, 0x20, 0x01, 0x20, 0x02, ...op(0x01), 0x02, 0x10, 0x0b] });
        out.push({ name: "wait64" + sfx, params: [A, I64, I64], results: [I32], body: [0x00, 0x20, 0x00, 0x20, 0x01, 0x20, 0x02, ...op(0x02), 0x03, 0x18, 0x0b] });
        out.push({ name: "fence" + sfx, params: [], results: [I32], body: [0x00, ...op(0x03), 0x00, 0x41, 0x2a, 0x0b] });
    }
    return out;
}
function checkWaitNotify(e, memory, is64) {
    const mem = new Uint8Array(memory.buffer);
    const A = n => is64 ? BigInt(n) : n;
    for (const sfx of ["", "_long"]) {
        // notify's offset is 8, wait32's 16, wait64's 24.
        const v32 = Number(BigInt.asIntN(32, readLE(mem, 16 + 16, 4)));
        const v64 = BigInt.asIntN(64, readLE(mem, 32 + 24, 8));
        if (e["notify" + sfx](A(8), 1) !== 0)
            throw new Error("notify" + sfx);
        if (e["wait32" + sfx](A(16), v32 ^ 1, 0n) !== 1 || e["wait32" + sfx](A(16), v32, 0n) !== 2)
            throw new Error("wait32" + sfx);
        if (e["wait64" + sfx](A(32), v64 ^ 1n, 0n) !== 1 || e["wait64" + sfx](A(32), v64, 0n) !== 2)
            throw new Error("wait64" + sfx);
        if (e["fence" + sfx]() !== 42)
            throw new Error("fence" + sfx);
        shouldTrap(() => e["notify" + sfx](A(mem.length - 8 - 2), 1), "notify" + sfx + " misaligned", [UNALIGNED, OOB]);
        shouldTrap(() => e["notify" + sfx](A(mem.length - 8), 1), "notify" + sfx + " past the end", [OOB]);
    }
}

for (const shared of [false, true]) {
    const tag = shared ? "shared" : "non-shared";
    const { exports: e, fns } = build([{ is64: false, pages: 2, shared, maximum: 4 }], forms, waitNotifyExtras(I32));
    fill(e.memory0);
    exercise(e, fns, () => e.memory0, 24);
    for (const fn of fns) {
        shouldTrap(call(e, fn, alignUp(fn, 4 * 65536)), `${fn.name} (${tag}) far past the end`, [OOB]);
        shouldTrap(call(e, fn, alignUp(fn, 0x7fff0000)), `${fn.name} (${tag}) far, far past the end`, [OOB]);
    }
    if (shared)
        checkWaitNotify(e, e.memory0, false);
    e.memory0.grow(1);
    fill(e.memory0);
    exercise(e, fns, () => e.memory0, 2);
    if (shared)
        checkWaitNotify(e, e.memory0, false);
}

// Two memories, memory 1 64-bit (shared or not).
for (const shared of [false, true]) {
    const tag = shared ? "shared" : "non-shared";
    const multi = build([{ is64: false, pages: 1, shared, maximum: 2 }, { is64: true, pages: 1, shared, maximum: 2 }],
        [{ name: "o130", offset: 130 }, { name: "m1o3", offset: 3, memory: 1 }, { name: "m1o1000", offset: 1000, memory: 1 },
            { name: "m1pad", offset: 7, memory: 1, padMemory: true }]);
    fill(multi.exports.memory0);
    fill(multi.exports.memory1, 85);
    exercise(multi.exports, multi.fns, fn => fn.form.memory === 1 ? multi.exports.memory1 : multi.exports.memory0, 10);
    for (const fn of multi.fns) {
        shouldTrap(call(multi.exports, fn, alignUp(fn, 4 * 65536)), `${fn.name} (two ${tag} memories) far past the end`, [OOB]);
        if (fn.is64) {
            // In bounds only if memory 1's 64-bit address is truncated to 32 bits.
            shouldTrap(call(multi.exports, fn, alignUp(fn, 1n << 32n)), `${fn.name} (${tag} memory64 memory 1) at 2^32`, [OOB]);
            shouldTrap(call(multi.exports, fn, alignUp(fn, (1n << 32n) + 8n)), `${fn.name} (${tag} memory64 memory 1) at 2^32 + 8`, [OOB]);
        }
    }
}

// A 64-bit memory 0 of two pages next to a 32-bit memory 1 of one.
const mixed = build([{ is64: true, pages: 2 }, { is64: false, pages: 1 }],
    [{ name: "o129", offset: 129 }, { name: "m0pad", offset: 2, memory: 0, padMemory: true },
        { name: "m1o3", offset: 3, memory: 1 }, { name: "m1o1000", offset: 1000, memory: 1 },
        { name: "m1pad", offset: 6, memory: 1, padMemory: true }, { name: "o8", offset: 8 }]);
fill(mixed.exports.memory0, 51);
fill(mixed.exports.memory1, 170);
exercise(mixed.exports, mixed.fns, fn => fn.form.memory === 1 ? mixed.exports.memory1 : mixed.exports.memory0, 10);
for (const fn of mixed.fns) {
    shouldTrap(call(mixed.exports, fn, alignUp(fn, 4 * 65536)), `${fn.name} (mixed memories) far past the end`, [OOB]);
    if (fn.is64)
        shouldTrap(call(mixed.exports, fn, alignUp(fn, 1n << 32n)), `${fn.name} (mixed memories, memory64) at 2^32`, [OOB]);
    else
        shouldTrap(call(mixed.exports, fn, alignUp(fn, 0x80000000)), `${fn.name} (mixed memories, 32-bit) at 2^31`, [OOB]);
}

// A shared 64-bit memory 0, which the fast path also takes.
const m64 = build([{ is64: true, pages: 1, shared: true, maximum: 2 }],
    [{ name: "o127", offset: 127 }, { name: "o128", offset: 128 }, { name: "padded", offset: 4, padFlags: true }, { name: "o16", offset: 16 }],
    waitNotifyExtras(I64));
fill(m64.exports.memory0);
exercise(m64.exports, m64.fns, () => m64.exports.memory0, 10);
for (const fn of m64.fns)
    shouldTrap(call(m64.exports, fn, alignUp(fn, 1n << 32n)), `${fn.name} (memory64) at 2^32`, [OOB]);
checkWaitNotify(m64.exports, m64.exports.memory0, true);

// Memory64 offsets of 2^32 and more, up to 2^64 - 1, on memory 0 and memory 1: every access traps, including one
// whose address plus offset wraps around 2^64 to an in-bounds, aligned address. A trapping store writes nothing.
const hugeOffsets = [1n << 32n, (1n << 32n) + 8n, 1n << 63n, (1n << 64n) - 16n, (1n << 64n) - 8n];
const hugeForms = [];
for (const [i, offset] of hugeOffsets.entries()) {
    hugeForms.push({ name: `h${i}`, offset });
    hugeForms.push({ name: `m1h${i}`, offset, memory: 1 });
}
const huge = build([{ is64: true, pages: 1 }, { is64: true, pages: 1, shared: true, maximum: 1 }], hugeForms);
fill(huge.exports.memory0);
fill(huge.exports.memory1, 85);
for (let iteration = 0; iteration < 5; ++iteration) {
    for (const fn of huge.fns) {
        const mem = new Uint8Array((fn.form.memory === 1 ? huge.exports.memory1 : huge.exports.memory0).buffer);
        const size = BigInt(mem.length);
        const width = BigInt(fn.op[2]);
        const offset = fn.form.offset;
        const head = [...mem.slice(0, 64)];
        const tail = [...mem.slice(mem.length - 32)];
        for (const address of [0n, 8n, size, (1n << 64n) - 8n])
            shouldTrap(call(huge.exports, fn, address), `${fn.name} at ${address}`, [OOB]);
        // The address plus the offset wraps around 2^64 to 0, to 8 and to the last valid address.
        for (const target of [0n, 8n, size - width])
            shouldTrap(call(huge.exports, fn, ((1n << 64n) - offset + target) & ((1n << 64n) - 1n)), `${fn.name} wrapping to ${target}`, [OOB]);
        checkBytes([...mem.slice(0, 64)], head, `${fn.name}: a trapping access wrote memory`);
        checkBytes([...mem.slice(mem.length - 32)], tail, `${fn.name}: a trapping access wrote memory`);
    }
}
