//@ requireOptions("--useJSPI=1")
//@ runDefaultWasm()
//@ runDefaultWasm("--useJIT=0")
//@ runDefaultWasm("--useWasmIPInt=1", "--useBBQJIT=0", "--useOMGJIT=0")
//@ runDefaultWasm("--useConcurrentJIT=0", "--thresholdForOMGOptimizeAfterWarmUp=0", "--thresholdForOMGOptimizeSoon=0", "--thresholdForBBQOptimizeAfterWarmUp=0", "--thresholdForBBQOptimizeSoon=0")

// JSPI's pinball handlers (pinballHandlerFulfillFunction / pinballHandlerRejectFunction, the host functions of a
// suspension promise's fulfill and reject handlers): each resumption evacuates nothing but implants the suspended
// slice of Wasm frames below a sentinel frame, enters it with the resolved value in the first argument register and
// the evacuated callee saves, and takes the slice's result back when its last frame returns into the sentinel
// (exit_implanted_slice).
//
// - slices: one promising() call whose Wasm stack grows and shrinks between suspensions (the slice implanted each
//   time has a different size), every resolved value distinct and folded into i32 / i64 / f64 state, the result a
//   multi-value return (i32, i64, f64) checked against a JS model; repeated so the functions tier up while suspending.
// - callers: an outer function keeping many locals live across a call into a function that suspends (resolved) and
//   suspends again (rejected, caught in Wasm), so the evacuated callee saves the slice runs with, and the ones the
//   rejection's unwind leaves in the sentinel for the catch, reach the outer function's live values (in an optimizing
//   tier); checked against a JS model.
// - overflow: a slice of a deep Wasm stack resumed from deep in the JS stack, where it does not fit: the promising()
//   promise rejects with a RangeError, and the same slice shape resumed from a shallow stack completes.

import { instantiate } from "../wabt-wrapper.js"
import * as assert from "../assert.js"

// --- slices --------------------------------------------------------------------------------------------------------

const slicesWat = `
(module
  (import "env" "s" (func $s (param i32 i32) (result i32)))
  (global $acc64 (mut i64) (i64.const 0))
  (global $accf (mut f64) (f64.const 0))
  ;; Recurse to depth $d, suspending on the way down and on the way up; returns an i32 folded from the resolved values.
  (func $dive (param $d i32) (param $tag i32) (result i32)
    (local $v i32) (local $w i32) (local $k i64) (local $x f64)
    (local.set $k (i64.mul (i64.extend_i32_u (local.get $d)) (i64.const 0x10000000F)))
    (local.set $x (f64.convert_i32_u (local.get $d)))
    (local.set $v (call $s (local.get $tag) (local.get $d)))
    (if (i32.gt_u (local.get $d) (i32.const 0))
      (then
        (local.set $v (i32.add (local.get $v)
          (i32.mul (call $dive (i32.sub (local.get $d) (i32.const 1)) (local.get $tag)) (i32.const 3))))))
    (local.set $w (call $s (local.get $tag) (i32.add (local.get $d) (i32.const 10000))))
    (global.set $acc64 (i64.add (i64.mul (global.get $acc64) (i64.const 7))
                                (i64.add (local.get $k) (i64.extend_i32_u (local.get $w)))))
    (global.set $accf (f64.add (f64.mul (global.get $accf) (f64.const 0.5))
                               (f64.add (local.get $x) (f64.convert_i32_s (local.get $w)))))
    (i32.xor (local.get $v) (local.get $w)))
  (func (export "run") (param $depths i32) (param $seed i32) (result i32 i64 f64)
    (local $i i32) (local $r i32) (local $d i32)
    (global.set $acc64 (i64.extend_i32_u (local.get $seed)))
    (global.set $accf (f64.const 1))
    (block $done
      (loop $loop
        (br_if $done (i32.ge_u (local.get $i) (local.get $depths)))
        ;; depth: 0, 7, 1, 14, 2, 21, ... (big and small slices alternate)
        (local.set $d (select (i32.mul (local.get $i) (i32.const 7)) (i32.shr_u (local.get $i) (i32.const 1))
                              (i32.and (local.get $i) (i32.const 1))))
        (local.set $r (i32.add (i32.mul (local.get $r) (i32.const 31)) (call $dive (local.get $d) (local.get $i))))
        (local.set $i (i32.add (local.get $i) (i32.const 1)))
        (br $loop)))
    (local.get $r) (global.get $acc64) (global.get $accf))
)`;

function sValue(tag, d, seed) {
    return (Math.imul(tag + 1, 0x9E3779B1) ^ Math.imul(d + 3, 0x85EBCA77) ^ seed) | 0;
}

function slicesModel(depths, seed) {
    let acc64 = BigInt.asUintN(64, BigInt(seed >>> 0));
    let accf = 1;
    function dive(d, tag) {
        const k = BigInt.asUintN(64, BigInt(d) * 0x10000000Fn);
        const x = d;
        let v = sValue(tag, d, seed);
        if (d > 0)
            v = (v + Math.imul(dive(d - 1, tag), 3)) | 0;
        const w = sValue(tag, d + 10000, seed);
        acc64 = BigInt.asUintN(64, acc64 * 7n + k + BigInt(w >>> 0));
        accf = accf * 0.5 + (x + w);
        return v ^ w;
    }
    let r = 0;
    for (let i = 0; i < depths; i++) {
        const d = (i & 1) ? i * 7 : i >>> 1;
        r = (Math.imul(r, 31) + dive(d, i)) | 0;
    }
    return [r, BigInt.asIntN(64, acc64), accf];
}

async function testSlices() {
    let seed = 0;
    let calls = 0;
    const instance = await instantiate(slicesWat, {
        env: {
            s: new WebAssembly.Suspending(function (tag, d) {
                calls++;
                const v = sValue(tag, d, seed);
                if ((calls % 5) == 0)
                    return new Promise(resolve => setTimeout(() => resolve(v), 0));
                return Promise.resolve(v);
            }),
        },
    });
    const run = WebAssembly.promising(instance.exports.run);
    for (let round = 0; round < 12; round++) {
        seed = Math.imul(round + 1, 0x27D4EB2F);
        calls = 0;
        const depths = round < 8 ? 6 : 14;
        const result = await run(depths, seed);
        const expected = slicesModel(depths, seed);
        assert.eq(result.length, 3, "multi-value result");
        assert.eq(result[0], expected[0], `slices round ${round}: i32 result`);
        assert.eq(result[1], expected[1], `slices round ${round}: i64 result`);
        assert.eq(result[2], expected[2], `slices round ${round}: f64 result`);
    }
}

// --- callers -------------------------------------------------------------------------------------------------------

const callersWat = `
(module
  (import "env" "get" (func $get (param i32) (result i32)))
  (func $inner (param $i i32) (result i32)
    (local $r i32)
    (local.set $r (call $get (local.get $i)))
    (try
      (do
        (local.set $r (i32.add (local.get $r) (call $get (i32.add (local.get $i) (i32.const 1000000))))))
      (catch_all
        (local.set $r (i32.sub (local.get $r) (i32.const 1)))))
    (local.get $r))
  (func (export "outer") (param $n i32) (param $seed i32) (result f64)
    (local $i i32)
    (local $a i32) (local $b i32) (local $c i32) (local $d i32) (local $e i32) (local $f i32)
    (local $p i64) (local $q i64) (local $t i64)
    (local $x f64) (local $y f64) (local $z f64)
    (local.set $a (local.get $seed))
    (local.set $b (i32.add (local.get $seed) (i32.const 11)))
    (local.set $c (i32.mul (local.get $seed) (i32.const 3)))
    (local.set $d (i32.xor (local.get $seed) (i32.const 0x5a5a)))
    (local.set $e (i32.const 17))
    (local.set $f (i32.const -9))
    (local.set $p (i64.const 0x1111222233334444))
    (local.set $q (i64.extend_i32_s (local.get $seed)))
    (local.set $t (i64.const -5))
    (local.set $x (f64.const 0.25))
    (local.set $y (f64.convert_i32_s (local.get $seed)))
    (local.set $z (f64.const 3.5))
    (block $done
      (loop $loop
        (br_if $done (i32.ge_u (local.get $i) (local.get $n)))
        (local.set $a (i32.add (local.get $a) (call $inner (local.get $i))))
        (local.set $b (i32.xor (local.get $b) (local.get $a)))
        (local.set $c (i32.add (local.get $c) (i32.shl (local.get $b) (i32.const 1))))
        (local.set $d (i32.sub (local.get $d) (local.get $c)))
        (local.set $e (i32.add (local.get $e) (local.get $d)))
        (local.set $f (i32.xor (local.get $f) (local.get $e)))
        (local.set $p (i64.add (local.get $p) (i64.extend_i32_s (local.get $f))))
        (local.set $q (i64.xor (local.get $q) (local.get $p)))
        (local.set $t (i64.add (local.get $t) (i64.mul (local.get $q) (i64.const 5))))
        (local.set $x (f64.add (local.get $x) (f64.convert_i32_s (local.get $a))))
        (local.set $y (f64.sub (local.get $y) (local.get $x)))
        (local.set $z (f64.add (f64.mul (local.get $z) (f64.const 0.5)) (local.get $y)))
        (local.set $i (i32.add (local.get $i) (i32.const 1)))
        (br $loop)))
    (f64.add
      (f64.add
        (f64.convert_i32_s (i32.xor (i32.xor (local.get $a) (local.get $b)) (i32.xor (local.get $c) (local.get $d))))
        (f64.mul (f64.convert_i32_s (i32.xor (local.get $e) (local.get $f))) (f64.const 4294967296)))
      (f64.add
        (f64.convert_i64_s (i64.xor (i64.xor (local.get $p) (local.get $q)) (local.get $t)))
        (f64.add (local.get $x) (f64.add (local.get $y) (local.get $z))))))
)`;

function getValue(i, seed) {
    return (Math.imul(i, 0x2545F491) + seed) | 0;
}

function callersModel(n, seed) {
    const i32 = v => v | 0;
    const i64 = v => BigInt.asIntN(64, v);
    let a = seed, b = i32(seed + 11), c = Math.imul(seed, 3), d = seed ^ 0x5a5a, e = 17, f = -9;
    let p = 0x1111222233334444n, q = BigInt(seed), t = -5n;
    let x = 0.25, y = seed, z = 3.5;
    for (let i = 0; i < n; i++) {
        // inner: the first get resolves; the second rejects (caught: r - 1) when i is odd, else resolves.
        let r = getValue(i, seed);
        r = (i & 1) ? i32(r - 1) : i32(r + getValue(i + 1000000, seed));
        a = i32(a + r);
        b = b ^ a;
        c = i32(c + (b << 1));
        d = i32(d - c);
        e = i32(e + d);
        f = f ^ e;
        p = i64(p + BigInt(f));
        q = q ^ p;
        t = i64(t + i64(q * 5n));
        x = x + a;
        y = y - x;
        z = z * 0.5 + y;
    }
    return ((a ^ b) ^ (c ^ d)) + ((e ^ f) * 4294967296) + (Number(i64((p ^ q) ^ t)) + (x + (y + z)));
}

async function testCallers() {
    let seed = 0;
    const instance = await instantiate(callersWat, {
        env: {
            get: new WebAssembly.Suspending(function (i) {
                if (i >= 1000000 && (i & 1))
                    return Promise.reject(new Error(`rejected ${i}`));
                return Promise.resolve(getValue(i, seed));
            }),
        },
    }, { exceptions: true });
    const outer = WebAssembly.promising(instance.exports.outer);
    for (let round = 0; round < 30; round++) {
        seed = Math.imul(round + 7, 0x165667B1) | 0;
        const n = round < 20 ? 8 : 64;
        assert.eq(await outer(n, seed), callersModel(n, seed), `callers round ${round}`);
    }
}

// --- overflow ------------------------------------------------------------------------------------------------------

const overflowWat = `
(module
  (import "env" "s" (func $s (result i32)))
  (func $rec (export "rec") (param $n i32) (result i32)
    (if (result i32) (i32.eqz (local.get $n))
      (then (call $s))
      (else (i32.add (call $rec (i32.sub (local.get $n) (i32.const 1))) (i32.const 1)))))
)`;

async function testOverflow() {
    const instance = await instantiate(overflowWat, {
        env: { s: new WebAssembly.Suspending(() => Promise.resolve(1000)) },
    });
    const rec = WebAssembly.promising(instance.exports.rec);

    // A deep Wasm stack that still fits from here: the largest n (to within 1/16) for which promising(rec)(n) does
    // not overflow while suspending, then three quarters of it.
    async function fits(n) {
        try {
            assert.eq(await rec(n), 1000 + n, `rec(${n})`);
            return true;
        } catch (e) {
            assert.eq(e instanceof RangeError, true, `rec(${n}) overflowed: ${e}`);
            return false;
        }
    }
    let lo = 16, hi = 1 << 20;
    assert.eq(await fits(lo), true, "a shallow stack fits");
    while (hi - lo > (lo >> 4)) {
        const mid = (lo + hi) >>> 1;
        if (await fits(mid))
            lo = mid;
        else
            hi = mid;
    }
    const n = (lo * 3) >>> 2;

    // Suspend at depth n, then resume (drainMicrotasks) from as deep in the JS stack as the shell lets us, then from
    // progressively shallower: the deep resumptions either overflow while implanting the slice (the promise rejects
    // with a RangeError) or complete; at least the first must overflow, and the shallow ones complete.
    let overflowed = 0, completed = 0;
    for (let back = 0; back < 4; back++) {
        let outcome = null;
        const p = rec(n).then(v => { outcome = v; }, e => { outcome = e; });
        let deepest = 0;
        let resumed = false;
        function down(depth) {
            try {
                down(depth + 1);
            } catch (e) {
                if (!(e instanceof RangeError))
                    throw e;
                if (!deepest)
                    deepest = depth;
            }
            if (!resumed && deepest && depth <= deepest - 100 - back * 2000) {
                resumed = true;
                drainMicrotasks();
            }
        }
        down(0);
        drainMicrotasks();
        await p;
        if (outcome instanceof RangeError)
            overflowed++;
        else {
            assert.eq(outcome, 1000 + n, `resumed rec(${n}), ${back * 2000} frames back`);
            completed++;
        }
    }
    assert.eq(overflowed >= 1, true, `a deep resumption overflowed (overflowed ${overflowed}, completed ${completed})`);
    assert.eq(await rec(n), 1000 + n, `rec(${n}) resumed from a shallow stack`);
}

await testSlices();
await testCallers();
await testOverflow();
