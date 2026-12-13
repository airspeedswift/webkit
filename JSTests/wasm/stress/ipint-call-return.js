//@ skip if !$isSIMDPlatform
//@ runDefaultWasm()
//@ runDefaultWasm("--useWasmIPInt=1", "--useBBQJIT=0", "--useOMGJIT=0")
//@ runDefaultWasm("--useWasmIPInt=1", "--useBBQJIT=0", "--useOMGJIT=0", "--useWasmFastMemory=0")
//@ runDefaultWasm("--useJIT=0")
//@ runDefaultWasm("--useWasmIPInt=1", "--useConcurrentJIT=0", "--thresholdForBBQOptimizeAfterWarmUp=40", "--thresholdForOMGOptimizeAfterWarmUp=200")

// The IPInt's returns: a callee's results in x0..x7, q0..q7 (all 128 bits) and on the stack reach the caller's value
// stack in order (the call return location), and a function's results leave its value stack for those registers and
// the caller's stack slots (uINT), for every count and mix of types.
//
// - Callees returning 0..20 results cycling through i32, i64, f32, f64 and v128, and three fixed signatures: ten
//   i64s, ten v128s and twenty mixed values, so more than eight results go in general-purpose and in vector
//   registers and the rest on the stack (v128s on the stack too). Each caller in Wasm pops the results into locals
//   and hashes them in order (both halves of a v128); the callers reach the callee by call, call_indirect and
//   through a return_call (the tail-called function's results come back to the original caller), and the
//   callees run their results through uINT in the IPInt.
// - Single results of every type, the v128 one with two different halves.
// - The callees without v128 called from JS: the results as a JS array.
// - The calls in a loop, so the JIT run lines tier the callers and callees up and the IPInt returns into and from
//   BBQ / OMG code.

import { instantiate } from "../wabt-wrapper.js"
import * as assert from "../assert.js"

const TYPES = ["i32", "i64", "f32", "f64", "v128"];
const M64 = (1n << 64n) - 1n;
const PRIME = 1000003n;

const i32Value = (n, i) => (Math.imul(n + 1, 0x9E3779B1) + Math.imul(i + 7, 0x85EBCA77)) | 0;
const i64Value = (n, i) => BigInt.asIntN(64, (BigInt(n + 3) * 0x9E3779B97F4A7C15n + BigInt(i + 1) * 0xC2B2AE3D27D4EB4Fn) & M64);
const f32Value = (n, i) => (i & 1 ? -1 : 1) * (n * 10 + i + 0.25);
const f64Value = (n, i) => (n * 1000 + i) / 8 + 1e10 * (i & 1 ? -1 : 1);
const v128Lanes = (n, i) => { const a = i64Value(n, i + 50); return [a, BigInt.asIntN(64, a ^ 0x5555AAAA5555AAAAn)]; };
const f32Bits = (x) => { const b = new DataView(new ArrayBuffer(4)); b.setFloat32(0, x, true); return BigInt(b.getUint32(0, true)); };
const f64Bits = (x) => { const b = new DataView(new ArrayBuffer(8)); b.setFloat64(0, x, true); return b.getBigUint64(0, true); };
const mix = (acc, v) => (acc * PRIME + (v & M64)) & M64;

const SIGS = [];
for (let n = 0; n <= 20; ++n)
    SIGS.push(Array.from({ length: n }, (_, i) => TYPES[(i * 2 + n) % TYPES.length]));
SIGS.push(Array(10).fill("i64"));
SIGS.push(Array(10).fill("v128"));
SIGS.push(Array.from({ length: 20 }, (_, i) => ["i64", "v128", "f64", "i32", "v128", "f32"][i % 6]));
for (const t of TYPES)
    SIGS.push([t]);

function constant(t, n, i) {
    switch (t) {
    case "i32": return `(i32.const ${i32Value(n, i)})`;
    case "i64": return `(i64.const ${i64Value(n, i)})`;
    case "f32": return `(f32.const ${f32Value(n, i)})`;
    case "f64": return `(f64.const ${f64Value(n, i)})`;
    case "v128": { const [a, b] = v128Lanes(n, i); return `(v128.const i64x2 ${a} ${b})`; }
    }
}

function hashValue(t, local) {
    const step = (v) => `(local.set $acc (i64.add (i64.mul (local.get $acc) (i64.const ${PRIME})) ${v}))`;
    switch (t) {
    case "i32": return step(`(i64.extend_i32_u (local.get ${local}))`);
    case "i64": return step(`(local.get ${local})`);
    case "f32": return step(`(i64.extend_i32_u (i32.reinterpret_f32 (local.get ${local})))`);
    case "f64": return step(`(i64.reinterpret_f64 (local.get ${local}))`);
    case "v128": return step(`(i64x2.extract_lane 0 (local.get ${local}))`) + step(`(i64x2.extract_lane 1 (local.get ${local}))`);
    }
}

function expected(n, sig) {
    let acc = 0n;
    sig.forEach((t, i) => {
        switch (t) {
        case "i32": acc = mix(acc, BigInt(i32Value(n, i) >>> 0)); break;
        case "i64": acc = mix(acc, i64Value(n, i)); break;
        case "f32": acc = mix(acc, f32Bits(f32Value(n, i))); break;
        case "f64": acc = mix(acc, f64Bits(f64Value(n, i))); break;
        case "v128": { const [a, b] = v128Lanes(n, i); acc = mix(mix(acc, a), b); break; }
        }
    });
    return BigInt.asIntN(64, acc);
}

let wat = `(module\n  (table $t ${SIGS.length} funcref)\n`;
SIGS.forEach((sig, n) => {
    const results = sig.length ? `(result ${sig.join(" ")})` : "";
    wat += `  (type $sig${n} (func ${results}))\n`;
    wat += `  (func $ret${n} (export "ret${n}") (type $sig${n}) ${sig.map((t, i) => constant(t, n, i)).join(" ")})\n`;
    wat += `  (func $tail${n} (type $sig${n}) (return_call $ret${n}))\n`;
    wat += `  (elem (i32.const ${n}) func $ret${n})\n`;
    const locals = sig.map((t, i) => `(local $l${i} ${t})`).join(" ");
    const pops = sig.map((_, i) => `(local.set $l${sig.length - 1 - i})`).join(" ");
    const hash = sig.map((t, i) => hashValue(t, `$l${i}`)).join(" ");
    const body = (callExpr) => `(param $how i32) (result i64) (local $acc i64) ${locals} ${callExpr} ${pops} ${hash} (local.get $acc)`;
    wat += `  (func (export "call${n}") ${body(`
      (if (i32.eq (local.get $how) (i32.const 0)) (then (call $ret${n}) ${pops} ${hash} (return (local.get $acc))))
      (if (i32.eq (local.get $how) (i32.const 1)) (then (call_indirect (type $sig${n}) (i32.const ${n})) ${pops} ${hash} (return (local.get $acc))))
      (call $tail${n})`)})\n`;
});
wat += `)`;

async function test() {
    const instance = await instantiate(wat, {}, { simd: true, tail_call: true });
    const exports = instance.exports;
    for (let iteration = 0; iteration < 120; ++iteration) {
        SIGS.forEach((sig, n) => {
            const want = expected(n, sig);
            for (let how = 0; how < 3; ++how)
                assert.eq(exports[`call${n}`](how), want, `results of [${sig}] through call kind ${how}`);
        });
    }
    // From JS: the callees without v128.
    SIGS.forEach((sig, n) => {
        if (sig.includes("v128"))
            return;
        const got = exports[`ret${n}`]();
        const values = sig.length == 1 ? [got] : (got === undefined ? [] : got);
        assert.eq(values.length, sig.length, `result count of [${sig}] from JS`);
        sig.forEach((t, i) => {
            switch (t) {
            case "i32": assert.eq(values[i], i32Value(n, i)); break;
            case "i64": assert.eq(values[i], i64Value(n, i)); break;
            case "f32": assert.eq(values[i], Math.fround(f32Value(n, i))); break;
            case "f64": assert.eq(values[i], f64Value(n, i)); break;
            }
        });
    });
}

await assert.asyncTest(test());
