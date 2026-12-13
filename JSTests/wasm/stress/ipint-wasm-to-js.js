//@ skip if !$isSIMDPlatform
//@ runDefaultWasm()
//@ runDefaultWasm("--useJIT=0")
//@ runDefaultWasm("--useJIT=0", "--useWasmFastMemory=0")
//@ runDefaultWasm("--useJIT=0", "--forceTrapAwareStackChecks=1")

// Wasm calling JS imports. With the JIT off every import goes through the interpreted Wasm-to-JS wrapper
// (wasm_to_js_wrapper_entry); with the JIT on, through the JIT's wasmToJS stub, the same checks hold.
//
// - Imports of 0..30 parameters cycling through i32, i64, f32, f64, externref and funcref (so more than eight go in
//   general-purpose and in floating-point registers and the rest on the stack, and some funcrefs are null), each
//   returning one value of a type that cycles too: the JS callee checks every argument it receives, and Wasm
//   returns the callee's result to JS, which checks it. Plus 12-argument all-i32 and all-f64 imports.
// - Multi-value results: four mixed, two f64 (swapped from the arguments), two i32 (swapped), ten i32 and ten f64
//   (more than the result registers, so some come back on the stack).
// - JS results converted on the way back (ToInt32, ToBigInt64, fround, NaN), and conversions that throw.
// - v128 in an import's signature: a TypeError at the call, before the callee runs.
// - A throw from JS through Wasm to JS, caught by try_table's catch_all in Wasm too; the exception path from the
//   result marshalling; mutual recursion Wasm -> JS -> Wasm ... to a RangeError, after which the instance works.
// - Monomorphic and polymorphic callees: one import called in a loop; call_indirect over a table of imports (JS
//   closures, a bound function, a callable Proxy, a host function) cycling; the same JS function imported twice.
// - Around every import call the caller keeps state the callee must not disturb (a memory value, loop counters).

import { instantiate } from "../wabt-wrapper.js"
import * as assert from "../assert.js"

const KINDS = ["i32", "i64", "f32", "f64", "externref", "funcref"];
const MAXN = 30;
const M64 = (1n << 64n) - 1n;

function argType(n, i) { return KINDS[(i * 5 + n) % KINDS.length]; }
function resultType(n) { return KINDS[n % KINDS.length]; }

function i32Value(n, i) { return ((i + 1) * 0x01010101 ^ (n * 0x3b9aca07) ^ 0x5a5a5a5a) | 0; }
function i64Value(n, i) { return BigInt.asIntN(64, (BigInt(i + 1) * 0x0101010101010101n ^ (BigInt(n) << 40n) ^ 0x5a5a5a5a5a5a5a5an) & M64); }
function f32Value(n, i) { return Math.fround(i * 1.75 + n / 16 + 0.125); }
function f64Value(n, i) { return i * 1.125 + n * 1000 + 1 / 3; }
function funcIsNull(n, i) { return (n + i) % 3 == 0; }

function watConst(t, n, i) {
    switch (t) {
    case "i32": return `(i32.const ${i32Value(n, i)})`;
    case "i64": return `(i64.const ${i64Value(n, i)})`;
    case "f32": return `(f32.const ${f32Value(n, i)})`;
    case "f64": return `(f64.const ${f64Value(n, i)})`;
    case "externref": return `(local.get $e)`;
    case "funcref": return funcIsNull(n, i) ? `(ref.null func)` : `(local.get $f)`;
    }
}

function resultValue(t, n, ext, fn) {
    switch (t) {
    case "i32": return (n * 7919 - 100000) | 0;
    case "i64": return BigInt.asIntN(64, BigInt(n) * -0x123456789abcdefn);
    case "f32": return Math.fround(n / 3);
    case "f64": return n * 2.5 - 1 / 7;
    case "externref": return ext;
    case "funcref": return fn;
    }
}

let wat = `(module
  (type $ii (func (param i32 i32) (result i32)))
`;
for (let n = 0; n <= MAXN; ++n) {
    const params = Array.from({ length: n }, (_, i) => argType(n, i)).join(" ");
    wat += `  (import "js" "imp${n}" (func $imp${n} (param ${params}) (result ${resultType(n)})))\n`;
}
wat += `
  (import "js" "i32x12" (func $i32x12 (param i32 i32 i32 i32 i32 i32 i32 i32 i32 i32 i32 i32) (result i32)))
  (import "js" "f64x12" (func $f64x12 (param f64 f64 f64 f64 f64 f64 f64 f64 f64 f64 f64 f64) (result f64)))
  (import "js" "mv4" (func $mv4 (result i32 i64 f32 f64)))
  (import "js" "swapF" (func $swapF (param f64 f64) (result f64 f64)))
  (import "js" "swapI" (func $swapI (param i32 i32) (result i32 i32)))
  (import "js" "tenI" (func $tenI (param i32) (result i32 i32 i32 i32 i32 i32 i32 i32 i32 i32)))
  (import "js" "tenF" (func $tenF (param f64) (result f64 f64 f64 f64 f64 f64 f64 f64 f64 f64)))
  (import "js" "toI32" (func $toI32 (param i32) (result i32)))
  (import "js" "toI64" (func $toI64 (param i32) (result i64)))
  (import "js" "toF32" (func $toF32 (param i32) (result f32)))
  (import "js" "toF64" (func $toF64 (param i32) (result f64)))
  (import "js" "v128Param" (func $v128Param (param i32 v128) (result i32)))
  (import "js" "v128Result" (func $v128Result (param i32) (result v128)))
  (import "js" "thrower" (func $thrower (param i32) (result i32)))
  (import "js" "rec" (func $rec (param i32) (result i32)))
  (import "js" "mono" (func $mono (param i32 f64) (result i32)))
  (import "js" "p0" (func $p0 (type $ii)))
  (import "js" "p1" (func $p1 (type $ii)))
  (import "js" "p2" (func $p2 (type $ii)))
  (import "js" "p3" (func $p3 (type $ii)))
  (import "js" "p4" (func $p4 (type $ii)))
  (import "js" "p5" (func $p5 (type $ii)))
  (import "js" "twiceA" (func $twiceA (type $ii)))
  (import "js" "twiceB" (func $twiceB (type $ii)))
  (memory 1)
  (table $tab 6 funcref)
  (elem (table $tab) (i32.const 0) func $p0 $p1 $p2 $p3 $p4 $p5)
`;
for (let n = 0; n <= MAXN; ++n) {
    const args = Array.from({ length: n }, (_, i) => watConst(argType(n, i), n, i)).join(" ");
    // the caller's state around the call: memory[8 * n] and a local, checked after the call (else unreachable)
    wat += `  (func (export "call${n}") (param $e externref) (param $f funcref) (result ${resultType(n)})
    (local $k i32) (local $r ${resultType(n)})
    (i32.store (i32.const ${8 * n}) (i32.const ${0x1234 + n}))
    (local.set $k (i32.const ${0x777 + n}))
    (local.set $r (call $imp${n} ${args}))
    (if (i32.ne (i32.load (i32.const ${8 * n})) (i32.const ${0x1234 + n})) (then unreachable))
    (if (i32.ne (local.get $k) (i32.const ${0x777 + n})) (then unreachable))
    (local.get $r))
`;
}
wat += `
  (func (export "callI32x12") (result i32)
    (call $i32x12 (i32.const 1) (i32.const 2) (i32.const 3) (i32.const 4) (i32.const 5) (i32.const 6)
                  (i32.const 7) (i32.const 8) (i32.const 9) (i32.const 10) (i32.const 11) (i32.const 12)))
  (func (export "callF64x12") (result f64)
    (call $f64x12 (f64.const 1.5) (f64.const 2.5) (f64.const 3.5) (f64.const 4.5) (f64.const 5.5) (f64.const 6.5)
                  (f64.const 7.5) (f64.const 8.5) (f64.const 9.5) (f64.const 10.5) (f64.const 11.5) (f64.const 12.5)))
  (func (export "callMv4") (result i32 i64 f32 f64) (call $mv4))
  (func (export "callSwapF") (param f64 f64) (result f64 f64) (call $swapF (local.get 0) (local.get 1)))
  (func (export "callSwapI") (param i32 i32) (result i32 i32) (call $swapI (local.get 0) (local.get 1)))
  (func (export "callTenI") (param i32) (result i32 i32 i32 i32 i32 i32 i32 i32 i32 i32) (call $tenI (local.get 0)))
  (func (export "callTenF") (param f64) (result f64 f64 f64 f64 f64 f64 f64 f64 f64 f64) (call $tenF (local.get 0)))
  (func (export "callToI32") (param i32) (result i32) (call $toI32 (local.get 0)))
  (func (export "callToI64") (param i32) (result i64) (call $toI64 (local.get 0)))
  (func (export "callToF32") (param i32) (result f32) (call $toF32 (local.get 0)))
  (func (export "callToF64") (param i32) (result f64) (call $toF64 (local.get 0)))
  (func (export "callV128Param") (result i32) (call $v128Param (i32.const 1) (v128.const i64x2 1 2)))
  (func (export "callV128Result") (result i32) (i32x4.extract_lane 0 (call $v128Result (i32.const 1))))
  (func (export "callThrower") (param i32) (result i32) (call $thrower (local.get 0)))
  (func (export "catchThrower") (param i32) (result i32)
    (block $caught
      (try_table (catch_all $caught)
        (drop (call $thrower (local.get 0))))
      (return (i32.const -1)))
    (i32.const 42))
  (func (export "recurse") (param i32) (result i32) (call $rec (i32.add (local.get 0) (i32.const 1))))
  ;; the same import n times, monomorphic after its first call; the caller's loop state survives every call
  (func (export "monoLoop") (param $n i32) (result i32)
    (local $i i32) (local $sum i32)
    (i32.store (i32.const 1024) (i32.const 0x55aa))
    (block $done (loop $l
      (br_if $done (i32.ge_u (local.get $i) (local.get $n)))
      (local.set $sum (i32.add (local.get $sum)
        (call $mono (local.get $i) (f64.convert_i32_u (local.get $i)))))
      (local.set $i (i32.add (local.get $i) (i32.const 1)))
      (br $l)))
    (if (i32.ne (i32.load (i32.const 1024)) (i32.const 0x55aa)) (then unreachable))
    (local.get $sum))
  ;; call_indirect cycling over six imported callees
  (func (export "polyLoop") (param $n i32) (result i32)
    (local $i i32) (local $sum i32)
    (block $done (loop $l
      (br_if $done (i32.ge_u (local.get $i) (local.get $n)))
      (local.set $sum (i32.xor (i32.mul (local.get $sum) (i32.const 31))
        (call_indirect $tab (type $ii) (local.get $i) (i32.const 3) (i32.rem_u (local.get $i) (i32.const 6)))))
      (local.set $i (i32.add (local.get $i) (i32.const 1)))
      (br $l)))
    (local.get $sum))
  (func (export "twice") (param i32) (result i32)
    (i32.add (call $twiceA (local.get 0) (i32.const 1)) (call $twiceB (local.get 0) (i32.const 2))))
)
`;

async function test() {
    const ext = { tag: "ext" };
    let fn = null;
    let calls = 0;
    const imports = { js: {} };
    for (let n = 0; n <= MAXN; ++n) {
        imports.js["imp" + n] = function (...args) {
            ++calls;
            assert.eq(args.length, n, `imp${n} argument count`);
            for (let i = 0; i < n; ++i) {
                const t = argType(n, i), a = args[i];
                switch (t) {
                case "i32": assert.eq(a, i32Value(n, i), `imp${n} arg ${i} i32`); break;
                case "i64": assert.eq(a, i64Value(n, i), `imp${n} arg ${i} i64`); break;
                case "f32": assert.eq(a, f32Value(n, i), `imp${n} arg ${i} f32`); break;
                case "f64": assert.eq(a, f64Value(n, i), `imp${n} arg ${i} f64`); break;
                case "externref": assert.truthy(a === ext, `imp${n} arg ${i} externref`); break;
                case "funcref": assert.truthy(a === (funcIsNull(n, i) ? null : fn), `imp${n} arg ${i} funcref`); break;
                }
            }
            return resultValue(resultType(n), n, ext, fn);
        };
    }
    imports.js.i32x12 = (...a) => { assert.eq(a, [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12], "i32x12"); return a.reduce((x, y) => x * 3 + y, 0); };
    imports.js.f64x12 = (...a) => { assert.eq(a, [1.5, 2.5, 3.5, 4.5, 5.5, 6.5, 7.5, 8.5, 9.5, 10.5, 11.5, 12.5], "f64x12"); return a.reduce((x, y) => x * 3 + y, 0); };
    imports.js.mv4 = () => [-5, -6n, 1.5, 2.25];
    imports.js.swapF = (a, b) => [b, a];
    imports.js.swapI = (a, b) => [b, a];
    imports.js.tenI = (x) => Array.from({ length: 10 }, (_, i) => x * 10 + i);
    imports.js.tenF = (x) => Array.from({ length: 10 }, (_, i) => x + i / 4);
    const conversions = [
        [3.7, -2.5, "12", 2 ** 32 + 5, true, null],
        [5n, -1n, 2n ** 64n + 3n, "7", 1],
        [1 / 3, 1e40, -0, "0.5"],
        [undefined, "x", 0.1, -0],
    ];
    imports.js.toI32 = (i) => conversions[0][i];
    imports.js.toI64 = (i) => conversions[1][i];
    imports.js.toF32 = (i) => conversions[2][i];
    imports.js.toF64 = (i) => conversions[3][i];
    let v128Calls = 0;
    imports.js.v128Param = () => { ++v128Calls; return 0; };
    imports.js.v128Result = () => { ++v128Calls; return 0; };
    const boom = new Error("boom");
    imports.js.thrower = (i) => {
        if (i == 0) throw boom;
        if (i == 1) return { valueOf() { throw boom; } };
        if (i == 2) throw 17;
        return i;
    };
    let e;
    imports.js.rec = (n) => e.recurse(n);
    let monoCalls = 0;
    imports.js.mono = (i, d) => { ++monoCalls; assert.eq(d, i); return i * 3 + 1; };
    const poly = [
        (a, b) => a + b,
        (a, b) => a - b,
        function (a, b) { return a * b; },
        ((a, b) => (a ^ b) + 1000).bind(null),
        new Proxy(function (a, b) { return a | b; }, {}),
        Math.imul,
    ];
    for (let i = 0; i < 6; ++i)
        imports.js["p" + i] = poly[i];
    const shared = (a, b) => a * 100 + b;
    imports.js.twiceA = shared;
    imports.js.twiceB = shared;

    const instance = await instantiate(wat, imports, { simd: true, reference_types: true, multi_value: true, exceptions: true });
    e = instance.exports;
    fn = e.callI32x12;

    for (let iteration = 0; iteration < 20; ++iteration) {
        for (let n = 0; n <= MAXN; ++n) {
            const before = calls;
            const r = e["call" + n](ext, fn);
            assert.eq(calls, before + 1, `call${n} ran its import`);
            const t = resultType(n), expected = resultValue(t, n, ext, fn);
            if (t == "externref" || t == "funcref")
                assert.truthy(r === expected, `call${n} result ${t}`);
            else
                assert.eq(r, expected, `call${n} result ${t}`);
        }
        assert.eq(e.callI32x12(), [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12].reduce((x, y) => x * 3 + y, 0));
        assert.eq(e.callF64x12(), [1.5, 2.5, 3.5, 4.5, 5.5, 6.5, 7.5, 8.5, 9.5, 10.5, 11.5, 12.5].reduce((x, y) => x * 3 + y, 0));
        assert.eq(e.callMv4(), [-5, -6n, 1.5, 2.25]);
        assert.eq(e.callSwapF(1.25, -7.5), [-7.5, 1.25]);
        assert.eq(e.callSwapI(11, -22), [-22, 11]);
        assert.eq(e.callTenI(iteration), Array.from({ length: 10 }, (_, i) => iteration * 10 + i));
        assert.eq(e.callTenF(iteration + 0.5), Array.from({ length: 10 }, (_, i) => iteration + 0.5 + i / 4));
    }

    assert.eq([0, 1, 2, 3, 4, 5].map(i => e.callToI32(i)), [3, -2, 12, 5, 1, 0]);
    assert.eq([0, 1, 2, 3].map(i => e.callToI64(i)), [5n, -1n, 3n, 7n]);
    assert.eq([0, 1, 2, 3].map(i => e.callToF32(i)), [Math.fround(1 / 3), Infinity, -0, 0.5]);
    assert.eq([0, 1, 2, 3].map(i => e.callToF64(i)), [NaN, NaN, 0.1, -0]);
    // ToBigInt64 of a Number throws (the result marshalling's exception path)
    for (let i = 0; i < 3; ++i)
        assert.throws(() => e.callToI64(4), TypeError, "");

    for (let i = 0; i < 3; ++i) {
        assert.throws(() => e.callV128Param(), TypeError, "");
        assert.throws(() => e.callV128Result(), TypeError, "");
    }
    assert.eq(v128Calls, 0, "a v128 signature never reaches the JS callee");

    for (let i = 0; i < 50; ++i) {
        assert.throwsExactly(() => e.callThrower(0), boom);
        assert.throwsExactly(() => e.callThrower(1), boom);
        assert.throwsExactly(() => e.callThrower(2), 17);
        assert.eq(e.callThrower(5), 5);
        assert.eq(e.catchThrower(0), 42);
        assert.eq(e.catchThrower(1), 42);
        assert.eq(e.catchThrower(3), -1);
    }

    for (let i = 0; i < 3; ++i) {
        assert.throws(() => e.recurse(0), RangeError, "");
        assert.eq(e.callSwapI(1, 2), [2, 1]);
        assert.eq(e.monoLoop(10), 3 * 45 + 10);
    }

    monoCalls = 0;
    const n = 5000;
    assert.eq(e.monoLoop(n), (3 * (n * (n - 1) / 2) + n) | 0);
    assert.eq(monoCalls, n);

    let expected = 0;
    for (let i = 0; i < 3000; ++i)
        expected = (Math.imul(expected, 31) ^ poly[i % 6](i, 3)) | 0;
    assert.eq(e.polyLoop(3000), expected);
    assert.eq(e.twice(7), 701 + 702);
}

await assert.asyncTest(test());
