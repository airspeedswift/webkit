// Wasm loads and stores whose memarg needs more than one byte (offsets of 128 and up), which the IPInt handles in a
// slow path apart from its one-byte fast path: every width, sign and zero extension, floats, and the traps
// (end past the memory, address + offset wrapping, past the memory's current size).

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

const I32 = 0x7f, I64 = 0x7e, F32 = 0x7d, F64 = 0x7c;
// [name, opcode, alignment, params, result]
const loads = [
    ["i32_load", 0x28, 2, I32], ["i64_load", 0x29, 3, I64], ["f32_load", 0x2a, 2, F32], ["f64_load", 0x2b, 3, F64],
    ["i32_load8_s", 0x2c, 0, I32], ["i32_load8_u", 0x2d, 0, I32], ["i32_load16_s", 0x2e, 1, I32],
    ["i32_load16_u", 0x2f, 1, I32], ["i64_load8_s", 0x30, 0, I64], ["i64_load8_u", 0x31, 0, I64],
    ["i64_load16_s", 0x32, 1, I64], ["i64_load16_u", 0x33, 1, I64], ["i64_load32_s", 0x34, 2, I64],
    ["i64_load32_u", 0x35, 2, I64],
];
const stores = [
    ["i32_store", 0x36, 2, I32], ["i64_store", 0x37, 3, I64], ["f32_store", 0x38, 2, F32], ["f64_store", 0x39, 3, F64],
    ["i32_store8", 0x3a, 0, I32], ["i32_store16", 0x3b, 1, I32], ["i64_store8", 0x3c, 0, I64],
    ["i64_store16", 0x3d, 1, I64], ["i64_store32", 0x3e, 2, I64],
];
const OFFSETS = [127, 128, 1000, 70000];

const types = [], funcs = [], exports = [], bodies = [];
function typeIndex(params, results) {
    const t = [0x60, ...vec(params), ...vec(results)];
    const key = t.join(",");
    let i = types.findIndex(x => x.join(",") === key);
    if (i < 0) { types.push(t); i = types.length - 1; }
    return i;
}
for (const offset of OFFSETS) {
    for (const [name, op, align, type] of loads) {
        funcs.push(typeIndex([I32], [type]));
        exports.push([`${name}_${offset}`, funcs.length - 1]);
        bodies.push([0x00, 0x20, 0x00, op, ...leb(align), ...leb(offset), 0x0b]);
    }
    for (const [name, op, align, type] of stores) {
        funcs.push(typeIndex([I32, type], []));
        exports.push([`${name}_${offset}`, funcs.length - 1]);
        bodies.push([0x00, 0x20, 0x00, 0x20, 0x01, op, ...leb(align), ...leb(offset), 0x0b]);
    }
}
const bytes = [0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00,
    ...section(1, vec(types)),
    ...section(3, vec(funcs.map(t => leb(t)))),
    ...section(5, vec([[0x00, ...leb(2)]])),  // two pages, no maximum
    ...section(7, vec([...exports.map(([n, i]) => [...str(n), 0x00, ...leb(i)]), [...str("memory"), 0x02, 0x00]])),
    ...section(10, vec(bodies.map(b => [...leb(b.length), ...b]))),
];
const instance = new WebAssembly.Instance(new WebAssembly.Module(new Uint8Array(bytes)));
const e = instance.exports;
let view = new DataView(e.memory.buffer);

function check(actual, expected, what) {
    if (!Object.is(actual, expected) && !(typeof expected === "number" && isNaN(expected) && isNaN(actual)))
        throw new Error(`${what}: got ${actual}, expected ${expected}`);
}
function shouldTrap(f, what) {
    let threw = null;
    try { f(); } catch (error) { threw = error; }
    if (!(threw instanceof WebAssembly.RuntimeError) || !String(threw).includes("Out of bounds memory access"))
        throw new Error(`${what}: expected an out-of-bounds trap, got ${threw}`);
}

const size = () => e.memory.buffer.byteLength;
const loadRef = {
    i32_load: (p) => view.getInt32(p, true), i64_load: (p) => view.getBigInt64(p, true),
    f32_load: (p) => view.getFloat32(p, true), f64_load: (p) => view.getFloat64(p, true),
    i32_load8_s: (p) => view.getInt8(p), i32_load8_u: (p) => view.getUint8(p),
    i32_load16_s: (p) => view.getInt16(p, true), i32_load16_u: (p) => view.getUint16(p, true),
    i64_load8_s: (p) => BigInt(view.getInt8(p)), i64_load8_u: (p) => BigInt(view.getUint8(p)),
    i64_load16_s: (p) => BigInt(view.getInt16(p, true)), i64_load16_u: (p) => BigInt(view.getUint16(p, true)),
    i64_load32_s: (p) => BigInt(view.getInt32(p, true)), i64_load32_u: (p) => BigInt(view.getUint32(p, true)),
};
const width = { i32_load: 4, i64_load: 8, f32_load: 4, f64_load: 8, i32_load8_s: 1, i32_load8_u: 1, i32_load16_s: 2,
    i32_load16_u: 2, i64_load8_s: 1, i64_load8_u: 1, i64_load16_s: 2, i64_load16_u: 2, i64_load32_s: 4, i64_load32_u: 4,
    i32_store: 4, i64_store: 8, f32_store: 4, f64_store: 8, i32_store8: 1, i32_store16: 2, i64_store8: 1,
    i64_store16: 2, i64_store32: 4 };
const storeValue = { i32_store: -123456789, i64_store: -0x123456789abcdefn, f32_store: 1.5, f64_store: -2.25e300,
    i32_store8: 0x1f2, i32_store16: 0x1f2f3, i64_store8: 0x1f2n, i64_store16: 0x1f2f3n, i64_store32: 0x1f2f3f4f5n };
const storeRef = {
    i32_store: (p) => view.getInt32(p, true), i64_store: (p) => view.getBigInt64(p, true),
    f32_store: (p) => view.getFloat32(p, true), f64_store: (p) => view.getFloat64(p, true),
    i32_store8: (p) => view.getUint8(p), i32_store16: (p) => view.getUint16(p, true),
    i64_store8: (p) => BigInt(view.getUint8(p)), i64_store16: (p) => BigInt(view.getUint16(p, true)),
    i64_store32: (p) => BigInt(view.getUint32(p, true)),
};
const storedExpect = { i32_store: -123456789, i64_store: -0x123456789abcdefn, f32_store: 1.5, f64_store: -2.25e300,
    i32_store8: 0xf2, i32_store16: 0xf2f3, i64_store8: 0xf2n, i64_store16: 0xf2f3n, i64_store32: 0xf2f3f4f5n };

for (let i = 0; i < size(); ++i)
    view.setUint8(i, (i * 131 + 7) & 0xff);

for (let iteration = 0; iteration < 300; ++iteration) {
    for (const offset of OFFSETS) {
        for (const [name] of loads) {
            for (const address of [0, 3, size() - offset - width[name]]) {
                if (address < 0)
                    continue;
                check(e[`${name}_${offset}`](address), loadRef[name](address + offset), `${name} offset ${offset} at ${address}`);
            }
            shouldTrap(() => e[`${name}_${offset}`](size() - offset - width[name] + 1), `${name} offset ${offset} one past the end`);
            shouldTrap(() => e[`${name}_${offset}`](-1), `${name} offset ${offset} at 0xffffffff`);
        }
        for (const [name] of stores) {
            const address = 64 + (iteration % 32);
            e[`${name}_${offset}`](address, storeValue[name]);
            check(storeRef[name](address + offset), storedExpect[name], `${name} offset ${offset} at ${address}`);
            shouldTrap(() => e[`${name}_${offset}`](size() - offset - width[name] + 1, storeValue[name]), `${name} offset ${offset} one past the end`);
        }
    }
}

// Past the memory's current size but below a guard-page memory's reservation: the access faults, and the fault is
// the trap whether the IPInt handler that faults is asm or Swift.
shouldTrap(() => e.i32_load_1000(4 * 65536), "i32.load far past the end");
shouldTrap(() => e.i64_store_128(3 * 65536, 1n), "i64.store far past the end");
e.memory.grow(1);
view = new DataView(e.memory.buffer);
check(e.i32_load_70000(size() - 70000 - 4), view.getInt32(size() - 4, true), "i32.load after grow");
shouldTrap(() => e.i32_load_70000(size() - 70000 - 3), "i32.load after grow, one past the end");
