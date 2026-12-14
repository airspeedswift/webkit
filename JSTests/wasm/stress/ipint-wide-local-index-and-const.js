//@ runDefaultWasm()
//@ runDefaultWasm("--useWasmIPInt=1", "--useBBQJIT=0", "--useOMGJIT=0")

// local.get, local.set and local.tee with an index of two LEB128 bytes or more, and i32.const with a constant of two
// bytes or more: the forms the IPInt's one-byte fast paths do not take, which it handles in a slow path. Each function
// is checked against the same computation in JS, in a loop, so the slow paths run many times and mix with the one-byte
// forms. The run lines pin the IPInt (no tier-up) and run the default tiering.

function uleb(n) {
    const out = [];
    do {
        let b = n & 0x7f;
        n >>>= 7;
        if (n !== 0)
            b |= 0x80;
        out.push(b);
    } while (n !== 0);
    return out;
}
function sleb(n) {
    const out = [];
    n |= 0;
    while (true) {
        const b = n & 0x7f;
        n >>= 7;
        if ((n === 0 && !(b & 0x40)) || (n === -1 && (b & 0x40))) {
            out.push(b);
            return out;
        }
        out.push(b | 0x80);
    }
}
function vec(items) { return [...uleb(items.length), ...items.flat()]; }
function section(id, bytes) { return [id, ...uleb(bytes.length), ...bytes]; }
function str(s) { return vec([...s].map(c => c.charCodeAt(0))); }

const LOCAL_GET = 0x20, LOCAL_SET = 0x21, LOCAL_TEE = 0x22, I32_CONST = 0x41, I32_ADD = 0x6a, I32_XOR = 0x73, DROP = 0x1a, END = 0x0b;
const get = i => [LOCAL_GET, ...uleb(i)];
const set = i => [LOCAL_SET, ...uleb(i)];
const tee = i => [LOCAL_TEE, ...uleb(i)];
const cst = v => [I32_CONST, ...sleb(v)];

// One parameter (local 0) and 20000 more i32 locals, so indices of 1, 2 and 3 LEB bytes.
const LOCALS = 20000;
const wide = [127, 128, 129, 200, 255, 256, 1000, 16383, 16384, 19999];
const consts = [0, 1, -1, 63, -64, 64, -65, 127, 128, -128, 8191, -8192, 8192, 1 << 20, -(1 << 20), 0x7fffffff, -0x80000000, 0x12345678];

// f(x): for each wide index i: set local i to x ^ c_i through local.set or local.tee (alternating), then sum
// local.get i over all of them, plus the untouched local 5000 (zero) and the parameter.
const body = [];
wide.forEach((i, k) => {
    body.push(...get(0), ...cst(consts[k]), I32_XOR);
    if (k & 1)
        body.push(...tee(i), DROP);
    else
        body.push(...set(i));
});
body.push(...get(0));
for (const i of wide)
    body.push(...get(i), I32_ADD);
body.push(...get(5000), I32_ADD);
// The constants on their own: sum them all onto the result.
for (const c of consts)
    body.push(...cst(c), I32_ADD);
body.push(END);
const func = [...vec([[...uleb(LOCALS), 0x7f]]), ...body];

const bytes = [0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00,
    ...section(1, vec([[0x60, 0x01, 0x7f, 0x01, 0x7f]])),
    ...section(3, vec([[0x00]])),
    ...section(7, vec([[...str("f"), 0x00, 0x00]])),
    ...section(10, vec([[...uleb(func.length), ...func]]))];

function expected(x) {
    let r = x | 0;
    wide.forEach((i, k) => { r = (r + ((x ^ consts[k]) | 0)) | 0; });
    for (const c of consts)
        r = (r + c) | 0;
    return r;
}

const { f } = new WebAssembly.Instance(new WebAssembly.Module(new Uint8Array(bytes))).exports;
const inputs = [0, 1, -1, 42, 0x7fffffff, -0x80000000, 0x55555555];
for (let n = 0; n < 2000; ++n) {
    const x = inputs[n % inputs.length] ^ n;
    const got = f(x), want = expected(x);
    if (got !== want)
        throw new Error(`f(${x}) = ${got}, expected ${want}`);
}
