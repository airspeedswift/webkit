//@ skip if !$isSIMDPlatform
//@ skip if $addressBits <= 32
//@ runDefaultWasm()
//@ runDefaultWasm("--useWasmFastMemory=0")
//@ runDefaultWasm("--useWasmIPInt=1", "--useWasmIPIntSIMD=1", "--useBBQJIT=0", "--useOMGJIT=0")
//@ runDefaultWasm("--useWasmIPInt=1", "--useWasmIPIntSIMD=1", "--useBBQJIT=0", "--useOMGJIT=0", "--useWasmFastMemory=0")

// Wasm SIMD loads and stores in every form the IPInt's one-byte fast path does not take, which it handles in a slow
// path: memargs that need more than one byte (offsets of 128 and up, a padded flags field, an explicit memory index,
// padded or not), another memory (32- or 64-bit, next to a memory of the other kind and size), a 64-bit memory, an
// overlong sub-opcode; and the traps (end past the memory, the address plus the offset wrapping around in 32 or in 64
// bits, a 64-bit address or offset of 2^32 and more that only fits if truncated, past the memory's current size, after
// a grow). Every SIMD memory instruction, each lane instruction at its highest lane. The run lines pin the IPInt (no
// tier-up) and cover the fast-memory and bounds-checked modes on their own.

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

const I32 = 0x7f, I64 = 0x7e, V128 = 0x7b;

// [name, sub-opcode, access width, kind, extra]
const ops = [
    ["v128_load", 0x00, 16, "load", { ref: "plain" }],
    ["v128_load8x8_s", 0x01, 8, "load", { ref: "ext", from: 1, signed: true }],
    ["v128_load8x8_u", 0x02, 8, "load", { ref: "ext", from: 1, signed: false }],
    ["v128_load16x4_s", 0x03, 8, "load", { ref: "ext", from: 2, signed: true }],
    ["v128_load16x4_u", 0x04, 8, "load", { ref: "ext", from: 2, signed: false }],
    ["v128_load32x2_s", 0x05, 8, "load", { ref: "ext", from: 4, signed: true }],
    ["v128_load32x2_u", 0x06, 8, "load", { ref: "ext", from: 4, signed: false }],
    ["v128_load8_splat", 0x07, 1, "load", { ref: "splat" }],
    ["v128_load16_splat", 0x08, 2, "load", { ref: "splat" }],
    ["v128_load32_splat", 0x09, 4, "load", { ref: "splat" }],
    ["v128_load64_splat", 0x0a, 8, "load", { ref: "splat" }],
    ["v128_store", 0x0b, 16, "store", {}],
    ["v128_load8_lane", 0x54, 1, "loadlane", { lane: 15 }],
    ["v128_load16_lane", 0x55, 2, "loadlane", { lane: 7 }],
    ["v128_load32_lane", 0x56, 4, "loadlane", { lane: 3 }],
    ["v128_load64_lane", 0x57, 8, "loadlane", { lane: 1 }],
    ["v128_store8_lane", 0x58, 1, "storelane", { lane: 15 }],
    ["v128_store16_lane", 0x59, 2, "storelane", { lane: 7 }],
    ["v128_store32_lane", 0x5a, 4, "storelane", { lane: 3 }],
    ["v128_store64_lane", 0x5b, 8, "storelane", { lane: 1 }],
    ["v128_load32_zero", 0x5c, 4, "load", { ref: "zero" }],
    ["v128_load64_zero", 0x5d, 8, "load", { ref: "zero" }],
];
const alignOf = (op) => {
    const w = op[0] === "v128_load" || op[0] === "v128_store" ? 16 : (op[3] === "load" && op[4].ref === "ext" ? 8 : op[2]);
    return Math.log2(w);
};

// A memarg form: the offset (a BigInt for the 64-bit offsets of 2^32 and more), the memory (an explicit index sets
// flags bit 6), a two-byte flags field, a two-byte memory index, a two-byte sub-opcode.
function memargBytes(op, form) {
    let flags = alignOf(op) | (form.memory !== undefined ? 0x40 : 0);
    const out = form.padFlags ? [flags | 0x80, 0x00] : [flags];
    if (form.memory !== undefined)
        out.push(...(form.padMemory ? [form.memory | 0x80, 0x00] : leb(form.memory)));
    out.push(...leb(form.offset));
    return out;
}
function simdOp(op, form) { return form.longOp ? [0xfd, op[1] | 0x80, 0x00] : [0xfd, ...leb(op[1])]; }

function build(memories, forms) {
    const types = [], funcs = [], exports = [], bodies = [], fns = [];
    function typeIndex(params, results) {
        const t = [0x60, ...vec(params), ...vec(results)];
        const key = t.join(",");
        let i = types.findIndex(x => x.join(",") === key);
        if (i < 0) { types.push(t); i = types.length - 1; }
        return i;
    }
    for (const form of forms) {
        const is64 = memories[form.memory ?? 0].is64;
        const A = is64 ? I64 : I32;
        for (const op of ops) {
            const [name, , width, kind, extra] = op;
            const access = [...simdOp(op, form), ...memargBytes(op, form), ...(extra.lane !== undefined ? [extra.lane] : [])];
            const makeVector = [0x20, 0x01, 0xfd, 0x12, 0x20, 0x02, 0xfd, 0x1e, 0x01];  // i64x2.splat, replace_lane 1
            let body;
            if (kind === "load") {
                funcs.push(typeIndex([A], [I64, I64]));
                body = [0x01, 0x01, V128, 0x20, 0x00, ...access, 0x21, 0x01,
                    0x20, 0x01, 0xfd, 0x1d, 0x00, 0x20, 0x01, 0xfd, 0x1d, 0x01, 0x0b];
            } else if (kind === "loadlane") {
                funcs.push(typeIndex([A, I64, I64], [I64, I64]));
                body = [0x01, 0x01, V128, 0x20, 0x00, ...makeVector, ...access, 0x21, 0x03,
                    0x20, 0x03, 0xfd, 0x1d, 0x00, 0x20, 0x03, 0xfd, 0x1d, 0x01, 0x0b];
            } else {
                funcs.push(typeIndex([A, I64, I64], []));
                body = [0x00, 0x20, 0x00, ...makeVector, ...access, 0x0b];
            }
            const exportName = `${name}_${form.name}`;
            exports.push([exportName, funcs.length - 1]);
            bodies.push(body);
            fns.push({ name: exportName, op, form, is64 });
        }
    }
    const bytes = [0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00,
        ...section(1, vec(types)),
        ...section(3, vec(funcs.map(t => leb(t)))),
        ...section(5, vec(memories.map(m => [m.is64 ? 0x04 : 0x00, ...leb(m.pages)]))),
        ...section(7, vec([...exports.map(([n, i]) => [...str(n), 0x00, ...leb(i)]),
            ...memories.map((m, i) => [...str(`memory${i}`), 0x02, ...leb(i)])])),
        ...section(10, vec(bodies.map(b => [...leb(b.length), ...b]))),
    ];
    const instance = new WebAssembly.Instance(new WebAssembly.Module(new Uint8Array(bytes)));
    return { exports: instance.exports, fns };
}

function shouldTrap(f, what) {
    let threw = null;
    try { f(); } catch (error) { threw = error; }
    if (!(threw instanceof WebAssembly.RuntimeError) || !String(threw).includes("Out of bounds memory access"))
        throw new Error(`${what}: expected an out-of-bounds trap, got ${threw}`);
}
function checkBytes(actual, expected, what) {
    for (let i = 0; i < expected.length; ++i) {
        if (actual[i] !== expected[i])
            throw new Error(`${what}: byte ${i} is ${actual[i]}, expected ${expected[i]} (got [${actual}], expected [${expected}])`);
    }
}
function pairToBytes(lo, hi) {
    const dv = new DataView(new ArrayBuffer(16));
    dv.setBigUint64(0, BigInt.asUintN(64, lo), true);
    dv.setBigUint64(8, BigInt.asUintN(64, hi), true);
    return [...new Uint8Array(dv.buffer)];
}
const VLO = -0x0f0e0d0c0b0a0908n, VHI = 0x7172737475767778n;
const VBYTES = pairToBytes(VLO, VHI);

function referenceLoad(op, mem, p) {
    const [, , width, kind, extra] = op;
    const src = [...mem.slice(p, p + width)];
    if (kind === "loadlane") {
        const out = [...VBYTES];
        out.splice(extra.lane * width, width, ...src);
        return out;
    }
    switch (extra.ref) {
    case "plain":
        return src;
    case "zero":
        return [...src, ...new Array(16 - width).fill(0)];
    case "splat":
        return Array.from({ length: 16 }, (_, i) => src[i % width]);
    case "ext": {
        const out = [];
        for (let i = 0; i < width; i += extra.from) {
            const negative = extra.signed && (src[i + extra.from - 1] & 0x80);
            out.push(...src.slice(i, i + extra.from), ...new Array(extra.from).fill(negative ? 0xff : 0));
        }
        return out;
    }
    }
    throw new Error("unknown load " + op[0]);
}

function addressArg(fn, address) { return fn.is64 ? BigInt.asIntN(64, BigInt(address)) : Number(BigInt.asIntN(32, BigInt(address))); }

function runLoadOrStore(e, fn, mem, address, what) {
    const [, , width, kind, extra] = fn.op;
    const f = e[fn.name];
    const a = addressArg(fn, address);
    const p = Number(address) + fn.form.offset;
    if (kind === "load" || kind === "loadlane") {
        const expected = referenceLoad(fn.op, mem, p);
        const [lo, hi] = kind === "load" ? f(a) : f(a, VLO, VHI);
        checkBytes(pairToBytes(lo, hi), expected, what);
        return;
    }
    const expected = kind === "store" ? VBYTES : VBYTES.slice(extra.lane * width, extra.lane * width + width);
    const saved = [...mem.slice(p, p + width)];
    const before = p > 0 ? mem[p - 1] : undefined;
    const after = p + width < mem.length ? mem[p + width] : undefined;
    f(a, VLO, VHI);
    checkBytes([...mem.slice(p, p + width)], expected, what);
    if (before !== undefined && mem[p - 1] !== before)
        throw new Error(`${what}: wrote the byte before the access`);
    if (after !== undefined && mem[p + width] !== after)
        throw new Error(`${what}: wrote the byte after the access`);
    // Restore the bytes for the loads that follow.
    mem.set(saved, p);
}
function callTrapping(e, fn, address) {
    const f = e[fn.name];
    const a = addressArg(fn, address);
    return fn.op[3] === "load" ? () => f(a) : () => f(a, VLO, VHI);
}

function exercise(e, fns, memoryOf, iterations) {
    for (let iteration = 0; iteration < iterations; ++iteration) {
        for (const fn of fns) {
            const memory = memoryOf(fn);
            const mem = new Uint8Array(memory.buffer);
            const size = mem.length;
            const width = fn.op[2];
            const offset = fn.form.offset;
            const last = size - offset - width;
            for (const address of [0, 3, 64 + (iteration % 32), last]) {
                if (address < 0)
                    continue;
                runLoadOrStore(e, fn, mem, address, `${fn.name} at ${address}`);
            }
            const tail = [...mem.slice(size - 32)];
            shouldTrap(callTrapping(e, fn, last + 1), `${fn.name} one past the end`);
            shouldTrap(callTrapping(e, fn, -1), `${fn.name} at address -1`);
            if (!fn.is64) {
                // The address plus the offset is past 2^32: in bounds only if the sum wraps around in 32 bits.
                const target = Math.min(3, offset - 1);
                shouldTrap(callTrapping(e, fn, 2 ** 32 - offset + target), `${fn.name} sum wrapping 32 bits to ${target}`);
            }
            if (fn.is64) {
                // The address plus the offset wraps around to 0; the start does not wrap but the end does.
                shouldTrap(callTrapping(e, fn, (1n << 64n) - BigInt(offset)), `${fn.name} start wrapping to 0`);
                shouldTrap(callTrapping(e, fn, (1n << 64n) - BigInt(offset) - BigInt(width) + 1n), `${fn.name} end wrapping to 0`);
            }
            checkBytes([...mem.slice(size - 32)], tail, `${fn.name}: a trapping store wrote memory`);
        }
    }
}

// A seed per memory, so that a load from the wrong memory reads different bytes.
function fill(memory, seed = 0) {
    const mem = new Uint8Array(memory.buffer);
    for (let i = 0; i < mem.length; ++i)
        mem[i] = (i * 131 + 7 + seed) & 0xff;
}

// One 32-bit memory of two pages, which can be a guard-page memory (the default): there, an access past the current
// size but within the reservation faults, and the fault is the trap whether the handler that faults is the fast or the
// slow one.
const forms = [
    { name: "o127", offset: 127 },
    { name: "o128", offset: 128 },
    { name: "o1000", offset: 1000 },
    { name: "o70000", offset: 70000 },
    { name: "padded", offset: 5, padFlags: true },
    { name: "mem0", offset: 9, memory: 0 },
    { name: "longop", offset: 200, longOp: true },
];
const { exports: e, fns } = build([{ is64: false, pages: 2 }], forms);
fill(e.memory0);
exercise(e, fns, () => e.memory0, 40);
for (const fn of fns) {
    shouldTrap(callTrapping(e, fn, 4 * 65536), `${fn.name} far past the end`);
    shouldTrap(callTrapping(e, fn, 0x7fff0000), `${fn.name} far, far past the end`);
}
e.memory0.grow(1);
fill(e.memory0);
exercise(e, fns, () => e.memory0, 2);

// Two memories, memory 1 64-bit.
const multi = build([{ is64: false, pages: 1 }, { is64: true, pages: 1 }],
    [{ name: "o130", offset: 130 }, { name: "m1o3", offset: 3, memory: 1 }, { name: "m1o1000", offset: 1000, memory: 1 },
        { name: "m1pad", offset: 7, memory: 1, padMemory: true }]);
fill(multi.exports.memory0);
fill(multi.exports.memory1, 85);
exercise(multi.exports, multi.fns, fn => fn.form.memory === 1 ? multi.exports.memory1 : multi.exports.memory0, 20);
for (const fn of multi.fns) {
    shouldTrap(callTrapping(multi.exports, fn, 4 * 65536), `${fn.name} (two memories) far past the end`);
    if (fn.is64) {
        // In bounds only if memory 1's 64-bit address is truncated to 32 bits.
        shouldTrap(callTrapping(multi.exports, fn, 1n << 32n), `${fn.name} (memory64 memory 1) at 2^32`);
        shouldTrap(callTrapping(multi.exports, fn, (1n << 32n) + 5n), `${fn.name} (memory64 memory 1) at 2^32 + 5`);
    }
}

// Two memories the other way around: a 64-bit memory 0 of two pages next to a 32-bit memory 1 of one, so each is
// zero-extended and bounds-checked as its own kind and size.
const mixed = build([{ is64: true, pages: 2 }, { is64: false, pages: 1 }],
    [{ name: "o129", offset: 129 }, { name: "m0pad", offset: 2, memory: 0, padMemory: true },
        { name: "m1o3", offset: 3, memory: 1 }, { name: "m1o1000", offset: 1000, memory: 1 },
        { name: "m1pad", offset: 6, memory: 1, padMemory: true }]);
fill(mixed.exports.memory0, 51);
fill(mixed.exports.memory1, 170);
exercise(mixed.exports, mixed.fns, fn => fn.form.memory === 1 ? mixed.exports.memory1 : mixed.exports.memory0, 20);
for (const fn of mixed.fns) {
    shouldTrap(callTrapping(mixed.exports, fn, 4 * 65536), `${fn.name} (mixed memories) far past the end`);
    if (fn.is64)
        shouldTrap(callTrapping(mixed.exports, fn, 1n << 32n), `${fn.name} (mixed memories, memory64) at 2^32`);
    else
        shouldTrap(callTrapping(mixed.exports, fn, 0x80000000), `${fn.name} (mixed memories, 32-bit) at 2^31`);
}

// A 64-bit memory 0, which the fast path also takes.
const m64 = build([{ is64: true, pages: 1 }], [{ name: "o127", offset: 127 }, { name: "o128", offset: 128 }, { name: "padded", offset: 4, padFlags: true }]);
fill(m64.exports.memory0);
exercise(m64.exports, m64.fns, () => m64.exports.memory0, 20);
for (const fn of m64.fns)
    shouldTrap(callTrapping(m64.exports, fn, 1n << 32n), `${fn.name} (memory64) at 2^32`);

// Memory64 offsets of 2^32 and more, up to 2^64 - 1, on memory 0 and memory 1: every access traps, including one
// whose address plus offset wraps around 2^64 to an in-bounds address, and one that would be in bounds if the offset
// were truncated to 32 bits. A trapping store writes nothing.
const hugeOffsets = [1n << 32n, (1n << 32n) + 3n, 1n << 63n, (1n << 64n) - 16n, (1n << 64n) - 1n];
const hugeForms = [];
for (const [i, offset] of hugeOffsets.entries()) {
    hugeForms.push({ name: `h${i}`, offset });
    hugeForms.push({ name: `m1h${i}`, offset, memory: 1 });
}
const huge = build([{ is64: true, pages: 1 }, { is64: true, pages: 1 }], hugeForms);
fill(huge.exports.memory0);
fill(huge.exports.memory1, 85);
for (let iteration = 0; iteration < 10; ++iteration) {
    for (const fn of huge.fns) {
        const mem = new Uint8Array((fn.form.memory === 1 ? huge.exports.memory1 : huge.exports.memory0).buffer);
        const size = BigInt(mem.length);
        const width = BigInt(fn.op[2]);
        const offset = fn.form.offset;
        const head = [...mem.slice(0, 64)];
        const tail = [...mem.slice(mem.length - 32)];
        for (const address of [0n, 3n, size, (1n << 64n) - 1n])
            shouldTrap(callTrapping(huge.exports, fn, address), `${fn.name} at ${address}`);
        // The address plus the offset wraps around 2^64 to 0, to 3 and to the last valid address.
        for (const target of [0n, 3n, size - width])
            shouldTrap(callTrapping(huge.exports, fn, ((1n << 64n) - offset + target) & ((1n << 64n) - 1n)), `${fn.name} wrapping to ${target}`);
        checkBytes([...mem.slice(0, 64)], head, `${fn.name}: a trapping store wrote memory`);
        checkBytes([...mem.slice(mem.length - 32)], tail, `${fn.name}: a trapping store wrote memory`);
    }
}
