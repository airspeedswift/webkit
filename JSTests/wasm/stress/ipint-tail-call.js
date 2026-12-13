//@ skip if !$isSIMDPlatform
//@ runDefaultWasm()
//@ runDefaultWasm("--useWasmIPInt=1", "--useBBQJIT=0", "--useOMGJIT=0")
//@ runDefaultWasm("--useWasmIPInt=1", "--useBBQJIT=0", "--useOMGJIT=0", "--useWasmFastMemory=0")
//@ runDefaultWasm("--useJIT=0")
//@ runDefaultWasm("--useWasmIPInt=1", "--useConcurrentJIT=0", "--thresholdForBBQOptimizeAfterWarmUp=40", "--thresholdForOMGOptimizeAfterWarmUp=200")

// The IPInt's tail calls: return_call, return_call_indirect and return_call_ref pass every argument (x0..x7, q0..q7
// at 128 bits, and the stack, v128s included) to a target whose frame replaces the caller's, recursion through them
// runs a million deep in constant stack, and a tail call into another instance or into JS returns through a restore
// frame that gives the original caller its own instance and memory back.
//
// - Targets of 0..22 parameters cycling through i32, i64, f32, f64 and v128, and three fixed signatures: ten i64s,
//   ten v128s and twenty mixed values; each hashes its parameters in order (both halves of a v128). An exported
//   function calls a middle function that passes constants on by a tail call; the middle function has fewer
//   parameters than the target (so the target's stack arguments need more space than the frame it replaces had),
//   or more.
// - A million-deep tail recursion of each kind, carrying an i64 and a v128 accumulator.
// - A function of instance A that tail-calls instance B's imported function (which reads B's memory and global),
//   called by A's code that then reads A's memory and global; and the same into a JS import that grows A's memory.
// - Restore frames in the other shapes: a function already returning into one (B, tail-called from A, tail-calls
//   instance C: no second restore frame), one below a frame whose caller passed stack arguments (a nonzero
//   callerStackArgSize), and stack arguments (twelve i64s) passed on through one.

import { instantiate } from "../wabt-wrapper.js"
import * as assert from "../assert.js"

const TYPES = ["i32", "i64", "f32", "f64", "v128"];
const M64 = (1n << 64n) - 1n;
const PRIME = 1000003n;

const i32Value = (n, i) => (Math.imul(n + 5, 0x9E3779B1) + Math.imul(i + 3, 0x85EBCA77)) | 0;
const i64Value = (n, i) => BigInt.asIntN(64, (BigInt(n + 1) * 0x9E3779B97F4A7C15n + BigInt(i + 9) * 0xC2B2AE3D27D4EB4Fn) & M64);
const f32Value = (n, i) => (i & 1 ? -1 : 1) * (n * 10 + i + 0.75);
const f64Value = (n, i) => (n * 1000 + i) / 4 + 1e11 * (i & 1 ? -1 : 1);
const v128Lanes = (n, i) => { const a = i64Value(n, i + 70); return [a, BigInt.asIntN(64, a ^ 0x3333CCCC3333CCCCn)]; };
const f32Bits = (x) => { const b = new DataView(new ArrayBuffer(4)); b.setFloat32(0, x, true); return BigInt(b.getUint32(0, true)); };
const f64Bits = (x) => { const b = new DataView(new ArrayBuffer(8)); b.setFloat64(0, x, true); return b.getBigUint64(0, true); };
const mix = (acc, v) => (acc * PRIME + (v & M64)) & M64;

const SIGS = [];
for (let n = 0; n <= 22; ++n)
    SIGS.push(Array.from({ length: n }, (_, i) => TYPES[(i * 3 + n) % TYPES.length]));
SIGS.push(Array(10).fill("i64"));
SIGS.push(Array(10).fill("v128"));
SIGS.push(Array.from({ length: 20 }, (_, i) => ["v128", "i64", "f32", "v128", "i32", "f64"][i % 6]));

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

// The middle functions: few parameters (0) or many (30 i64s, more stack space than any target needs).
const MANY = Array(30).fill("i64");
let wat = `(module\n  (table $t ${SIGS.length + 1} funcref)\n`;
SIGS.forEach((sig, n) => {
    const params = sig.map((t, i) => `(param $p${i} ${t})`).join(" ");
    wat += `  (type $sig${n} (func ${params} (result i64)))\n`;
    wat += `  (func $target${n} (type $sig${n}) ${params} (result i64) (local $acc i64) ${sig.map((t, i) => hashValue(t, `$p${i}`)).join(" ")} (local.get $acc))\n`;
    wat += `  (elem (i32.const ${n}) func $target${n})\n`;
    const args = sig.map((t, i) => constant(t, n, i)).join(" ");
    const tail = (how) => [
        `(return_call $target${n} ${args})`,
        `(return_call_indirect (type $sig${n}) ${args} (i32.const ${n}))`,
    ][how];
    for (let how = 0; how < 2; ++how) {
        wat += `  (func $few${n}_${how} (result i64) ${tail(how)})\n`;
        wat += `  (func $many${n}_${how} ${MANY.map(t => `(param ${t})`).join(" ")} (result i64) ${tail(how)})\n`;
        wat += `  (func (export "few${n}_${how}") (result i64) (call $few${n}_${how}))\n`;
        wat += `  (func (export "many${n}_${how}") (result i64) (call $many${n}_${how} ${MANY.map((_, i) => `(i64.const ${i})`).join(" ")}))\n`;
    }
});
// A million-deep tail recursion of each kind: (n, acc, vacc) -> acc + lanes of vacc.
wat += `
  (type $rec (func (param i64 i64 v128) (result i64)))
  (elem (i32.const ${SIGS.length}) func $recIndirect)
  (func $recDirect (type $rec)
    (if (result i64) (i64.eqz (local.get 0))
      (then (i64.add (local.get 1) (i64.add (i64x2.extract_lane 0 (local.get 2)) (i64x2.extract_lane 1 (local.get 2)))))
      (else (return_call $recDirect (i64.sub (local.get 0) (i64.const 1)) (i64.add (local.get 1) (local.get 0))
                                    (i64x2.add (local.get 2) (i64x2.splat (local.get 0)))))))
  (func $recIndirect (type $rec)
    (if (result i64) (i64.eqz (local.get 0))
      (then (i64.add (local.get 1) (i64.add (i64x2.extract_lane 0 (local.get 2)) (i64x2.extract_lane 1 (local.get 2)))))
      (else (return_call_indirect (type $rec) (i64.sub (local.get 0) (i64.const 1)) (i64.add (local.get 1) (local.get 0))
                                    (i64x2.add (local.get 2) (i64x2.splat (local.get 0))) (i32.const ${SIGS.length})))))
  (func (export "recDirect") (param i64) (result i64) (call $recDirect (local.get 0) (i64.const 0) (v128.const i64x2 1 2)))
  (func (export "recIndirect") (param i64) (result i64) (call $recIndirect (local.get 0) (i64.const 0) (v128.const i64x2 1 2)))
`;
wat += `)`;

// Cross-instance and JS: B's function reads B's memory and global; A's caller reads A's after the tail call returns.
const watB = `(module
  (memory 1) (data (i32.const 16) "\\07\\00\\00\\00")
  (global $g i32 (i32.const 1000))
  (func (export "b") (param i32 i64 v128) (result i32)
    (i32.add (i32.add (i32.load (i32.const 16)) (global.get $g))
             (i32.add (local.get 0) (i32.add (i32.wrap_i64 (local.get 1)) (i32x4.extract_lane 3 (local.get 2)))))))`;
const watA = `(module
  (import "b" "b" (func $b (param i32 i64 v128) (result i32)))
  (memory 1) (data (i32.const 16) "\\2a\\00\\00\\00")
  (global $g i32 (i32.const 50000))
  (func $toB (param i32) (result i32) (return_call $b (local.get 0) (i64.const 300) (v128.const i32x4 0 0 0 20)))
  ;; A's caller: the result, plus A's memory[16] and A's global, read after the tail-called function returned.
  (func (export "viaB") (param i32) (result i32)
    (i32.add (call $toB (local.get 0)) (i32.add (i32.load (i32.const 16)) (global.get $g))))
  (func (export "store") (param i32 i32) (i32.store (local.get 0) (local.get 1))))`;

// C reads C's memory; B (tail-called from A, so returning into A's restore frame) tail-calls C; twelve i64 parameters
// (four on the stack) through A into B.
const watC = `(module
  (memory 1) (data (i32.const 16) "\\05\\00\\00\\00")
  (global $g i32 (i32.const 300000))
  (func (export "c") (param i32 i64) (result i32)
    (i32.add (i32.add (i32.load (i32.const 16)) (global.get $g)) (i32.add (local.get 0) (i32.wrap_i64 (local.get 1))))))`;
const TWELVE = Array(12).fill("i64");
const twelveParams = TWELVE.map(t => `(param ${t})`).join(" ");
const twelveHash = TWELVE.map((_, i) => `(i64.mul (local.get ${i}) (i64.const ${i + 1}))`).reduce((x, y) => `(i64.add ${x} ${y})`);
const watB2 = `(module
  (import "c" "c" (func $c (param i32 i64) (result i32)))
  (memory 1) (data (i32.const 16) "\\09\\00\\00\\00")
  (func (export "bc") (param i32) (result i32) (return_call $c (i32.add (local.get 0) (i32.load (i32.const 16))) (i64.const 70)))
  (func (export "many") ${twelveParams} (result i64)
    (i64.add (i64.extend_i32_u (i32.load (i32.const 16))) ${twelveHash})))`;
const watA2 = `(module
  (import "b" "bc" (func $bc (param i32) (result i32)))
  (import "b" "many" (func $many ${twelveParams} (result i64)))
  (memory 1) (data (i32.const 16) "\\2a\\00\\00\\00")
  (global $g i32 (i32.const 50000))
  (func $toBC (param i32) (result i32) (return_call $bc (local.get 0)))
  (func (export "viaBC") (param i32) (result i32)
    (i32.add (call $toBC (local.get 0)) (i32.add (i32.load (i32.const 16)) (global.get $g))))
  ;; called with twelve arguments (four on the stack), tail-calls B with them reversed
  (func $toMany ${twelveParams} (result i64)
    (return_call $many ${TWELVE.map((_, i) => `(local.get ${11 - i})`).join(" ")}))
  (func (export "viaMany") (param i64) (result i64)
    (i64.add (call $toMany ${TWELVE.map((_, i) => `(i64.add (local.get 0) (i64.const ${i * 1000}))`).join(" ")})
             (i64.extend_i32_u (i32.add (i32.load (i32.const 16)) (global.get $g))))))`;

async function testRestoreFrameShapes() {
    const options = { tail_call: true };
    const c = (await instantiate(watC, {}, options)).exports;
    const b = (await instantiate(watB2, { c }, options)).exports;
    const a = (await instantiate(watA2, { b }, options)).exports;
    for (let i = 0; i < 2000; ++i) {
        // C: 5 + 300000 + (i + 9) + 70; then A: 42 + 50000.
        assert.eq(a.viaBC(i), 5 + 300000 + i + 9 + 70 + 42 + 50000, "a tail call into another instance from a frame returning into a restore frame");
        // B: 9 + sum (k + 1) * (i + (11 - k) * 1000); then A: 42 + 50000.
        let want = 9n;
        for (let k = 0; k < 12; ++k)
            want += BigInt(k + 1) * (BigInt(i) + BigInt((11 - k) * 1000));
        assert.eq(a.viaMany(BigInt(i)), want + 42n + 50000n, "stack arguments through a restore frame below a frame with stack arguments");
    }
}

async function test() {
    const options = { simd: true, tail_call: true };
    const exports = (await instantiate(wat, {}, options)).exports;
    for (let iteration = 0; iteration < 60; ++iteration) {
        SIGS.forEach((sig, n) => {
            const want = expected(n, sig);
            for (let how = 0; how < 2; ++how) {
                assert.eq(exports[`few${n}_${how}`](), want, `arguments [${sig}] through tail call kind ${how}, from a frame with no parameters`);
                assert.eq(exports[`many${n}_${how}`](), want, `arguments [${sig}] through tail call kind ${how}, from a frame with 30 parameters`);
            }
        });
    }
    const million = 1000000n;
    const recExpected = million * (million + 1n) / 2n + (1n + 2n + 2n * (million * (million + 1n) / 2n));
    assert.eq(exports.recDirect(million), recExpected, "a million-deep return_call recursion");
    assert.eq(exports.recIndirect(million), recExpected, "a million-deep return_call_indirect recursion");

    const b = (await instantiate(watB, {}, options)).exports;
    const a = (await instantiate(watA, { b }, options)).exports;
    for (let i = 0; i < 2000; ++i) {
        // B: 7 + 1000 + i + 300 + 20; then A: 42 + 50000.
        assert.eq(a.viaB(i), 7 + 1000 + i + 300 + 20 + 42 + 50000, "tail call into another instance");
    }
    a.store(16, 43);
    assert.eq(a.viaB(1), 7 + 1000 + 1 + 300 + 20 + 43 + 50000, "A's memory after the tail call into another instance");
}

// The JS import needs A's memory: the grow test runs on an instance whose memory is exported.
const watAMem = `(module
  (import "js" "grow" (func $grow (param i32) (result i32)))
  (memory (export "mem") 1) (data (i32.const 16) "\\2a\\00\\00\\00")
  (global $g i32 (i32.const 50000))
  (func $toJS (param i32) (result i32) (return_call $grow (local.get 0)))
  (func (export "viaJS") (param i32) (result i32)
    (i32.add (call $toJS (local.get 0)) (i32.add (i32.add (i32.load (i32.const 16)) (global.get $g)) (memory.size)))))`;

async function testJS() {
    let memory;
    const instance = await instantiate(watAMem, { js: { grow: (x) => { memory.grow(1); new Uint32Array(memory.buffer)[4] = 100 + x; return x + 1; } } }, { tail_call: true });
    memory = instance.exports.mem;
    for (let i = 1; i <= 50; ++i) {
        // grow: memory.size is i + 1 afterwards, memory[16] = 100 + i
        assert.eq(instance.exports.viaJS(i), (i + 1) + (100 + i) + 50000 + (i + 1), "tail call into JS that grows the caller's memory");
    }
}

await assert.asyncTest((async () => { await test(); await testJS(); await testRestoreFrameShapes(); })());
