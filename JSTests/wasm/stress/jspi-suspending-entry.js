//@ requireOptions("--useJSPI=1")
//@ runDefaultWasm()
//@ runDefaultWasm("--useJIT=0")
//@ runDefaultWasm("--useWasmIPInt=1", "--useBBQJIT=0", "--useOMGJIT=0")
//@ runDefaultWasm("--useConcurrentJIT=0", "--thresholdForOMGOptimizeAfterWarmUp=0", "--thresholdForOMGOptimizeSoon=0", "--thresholdForBBQOptimizeAfterWarmUp=0", "--thresholdForBBQOptimizeSoon=0")

// JSPI's suspending entry (enterWebAssemblySuspendingFunction, the host function of every WebAssembly.Suspending):
// it captures its caller's callee saves, which become the callee saves the suspended Wasm frames resume with, and
// either returns normally (the wrapped function threw, or the call is outside promising()) or teleports out of the
// evacuated frames to the promising() call.
//
// - repeat: one promising() call suspending hundreds of times in a loop, with i32 / i64 / f64 / externref locals
//   live across every suspending call (an optimizing tier keeps some in callee-saved registers), checked against a
//   JS model of the same arithmetic; called repeatedly so the function tiers up while suspending.
// - nested: suspensions at every depth of a recursive Wasm stack, and a suspending function that itself runs another
//   promising() call which suspends (a JSPI context inside the suspended one's resolution), three levels deep.
// - exceptions: the wrapped function throwing synchronously (the entry's normal return; caught in Wasm by catch_all,
//   or rejecting the promising() promise), a rejected promise thrown into the resumed Wasm and caught there, a Wasm
//   exception thrown after a resumption, a Suspending called outside promising() (SuspendError), and suspensions
//   resuming after each of those in the same loop.
// - gc: many suspensions pending at once, resolved out of order with full and eden collections between them and
//   inside the wrapped functions, externrefs held only by suspended frames checked by identity on resumption.

import { instantiate } from "../wabt-wrapper.js"
import * as assert from "../assert.js"

// --- repeat --------------------------------------------------------------------------------------------------------

const repeatWat = `
(module
  (import "env" "next" (func $next (param i32 externref) (result i32)))
  (memory (export "memory") 1)
  (func (export "run") (param $n i32) (param $seed i32) (param $obj externref) (result i32)
    (local $i i32) (local $r i32)
    (local $a i32) (local $b i32) (local $c i32) (local $d i32) (local $e i32) (local $f i32) (local $g i32) (local $h i32)
    (local $p i64) (local $q i64) (local $s i64)
    (local $x f64) (local $y f64) (local $z f64) (local $w f64)
    (local.set $a (i32.add (local.get $seed) (i32.const 1)))
    (local.set $b (i32.add (local.get $seed) (i32.const 2)))
    (local.set $c (i32.add (local.get $seed) (i32.const 3)))
    (local.set $d (i32.add (local.get $seed) (i32.const 4)))
    (local.set $e (i32.add (local.get $seed) (i32.const 5)))
    (local.set $f (i32.add (local.get $seed) (i32.const 6)))
    (local.set $g (i32.add (local.get $seed) (i32.const 7)))
    (local.set $h (i32.add (local.get $seed) (i32.const 8)))
    (local.set $p (i64.extend_i32_s (local.get $seed)))
    (local.set $q (i64.const 0x123456789))
    (local.set $s (i64.const -77))
    (local.set $x (f64.convert_i32_s (local.get $seed)))
    (local.set $y (f64.const 0.5))
    (local.set $z (f64.const -2.25))
    (local.set $w (f64.const 1e10))
    (block $done
      (loop $loop
        (br_if $done (i32.ge_u (local.get $i) (local.get $n)))
        (local.set $r (call $next (local.get $i) (local.get $obj)))
        (local.set $a (i32.add (local.get $a) (local.get $r)))
        (local.set $b (i32.xor (local.get $b) (local.get $a)))
        (local.set $c (i32.add (local.get $c) (i32.mul (local.get $b) (i32.const 3))))
        (local.set $d (i32.sub (local.get $d) (local.get $c)))
        (local.set $e (i32.add (local.get $e) (i32.shr_u (local.get $d) (i32.const 3))))
        (local.set $f (i32.xor (local.get $f) (local.get $e)))
        (local.set $g (i32.add (local.get $g) (local.get $f)))
        (local.set $h (i32.sub (local.get $h) (local.get $g)))
        (local.set $p (i64.add (local.get $p) (i64.extend_i32_s (local.get $r))))
        (local.set $q (i64.add (i64.mul (local.get $q) (i64.const 3)) (local.get $p)))
        (local.set $s (i64.xor (local.get $s) (local.get $q)))
        (local.set $x (f64.add (local.get $x) (f64.convert_i32_s (local.get $r))))
        (local.set $y (f64.add (f64.mul (local.get $y) (f64.const 0.5)) (local.get $x)))
        (local.set $z (f64.sub (local.get $z) (local.get $y)))
        (local.set $w (f64.add (f64.mul (local.get $w) (f64.const 0.75)) (local.get $z)))
        (local.set $i (i32.add (local.get $i) (i32.const 1)))
        (br $loop)))
    (i32.store offset=0 (i32.const 0) (local.get $a))
    (i32.store offset=4 (i32.const 0) (local.get $b))
    (i32.store offset=8 (i32.const 0) (local.get $c))
    (i32.store offset=12 (i32.const 0) (local.get $d))
    (i32.store offset=16 (i32.const 0) (local.get $e))
    (i32.store offset=20 (i32.const 0) (local.get $f))
    (i32.store offset=24 (i32.const 0) (local.get $g))
    (i32.store offset=28 (i32.const 0) (local.get $h))
    (i64.store offset=32 (i32.const 0) (local.get $p))
    (i64.store offset=40 (i32.const 0) (local.get $q))
    (i64.store offset=48 (i32.const 0) (local.get $s))
    (f64.store offset=56 (i32.const 0) (local.get $x))
    (f64.store offset=64 (i32.const 0) (local.get $y))
    (f64.store offset=72 (i32.const 0) (local.get $z))
    (f64.store offset=80 (i32.const 0) (local.get $w))
    (local.get $i))
)`;

function repeatModel(n, seed, results) {
    let a = (seed + 1) | 0, b = (seed + 2) | 0, c = (seed + 3) | 0, d = (seed + 4) | 0;
    let e = (seed + 5) | 0, f = (seed + 6) | 0, g = (seed + 7) | 0, h = (seed + 8) | 0;
    let p = BigInt(seed), q = 0x123456789n, s = -77n;
    let x = seed, y = 0.5, z = -2.25, w = 1e10;
    const i64 = v => BigInt.asIntN(64, v);
    for (let i = 0; i < n; i++) {
        const r = results[i];
        a = (a + r) | 0;
        b = b ^ a;
        c = (c + Math.imul(b, 3)) | 0;
        d = (d - c) | 0;
        e = (e + (d >>> 3)) | 0;
        f = f ^ e;
        g = (g + f) | 0;
        h = (h - g) | 0;
        p = i64(p + BigInt(r));
        q = i64(q * 3n + p);
        s = i64(s ^ q);
        x = x + r;
        y = y * 0.5 + x;
        z = z - y;
        w = w * 0.75 + z;
    }
    return { i32: [a, b, c, d, e, f, g, h], i64: [p, q, s], f64: [x, y, z, w] };
}

function checkRepeat(memory, n, seed, results, label) {
    const m = repeatModel(n, seed, results);
    const i32 = new Int32Array(memory.buffer, 0, 8);
    const i64 = new BigInt64Array(memory.buffer, 32, 3);
    const f64 = new Float64Array(memory.buffer, 56, 4);
    for (let k = 0; k < 8; k++)
        assert.eq(i32[k], m.i32[k], `${label}: i32 local ${k}`);
    for (let k = 0; k < 3; k++)
        assert.eq(i64[k], m.i64[k], `${label}: i64 local ${k}`);
    for (let k = 0; k < 4; k++)
        assert.eq(f64[k], m.f64[k], `${label}: f64 local ${k}`);
}

async function testRepeat() {
    let results = [];
    let expectedObj = null;
    let syncValue = false;
    const instance = await instantiate(repeatWat, {
        env: {
            next: new WebAssembly.Suspending(function (i, obj) {
                assert.eq(obj, expectedObj, "the externref argument");
                const r = (Math.imul(i, 2654435761) ^ (i << 7)) | 0;
                results.push(r);
                // A non-promise value suspends too (the spec requires it).
                if (syncValue && (i % 3) == 0)
                    return r;
                return Promise.resolve(r);
            }),
        },
    });
    const run = WebAssembly.promising(instance.exports.run);
    for (let round = 0; round < 40; round++) {
        results = [];
        expectedObj = { round };
        syncValue = (round & 1) == 1;
        const n = round < 30 ? 50 : 400;
        const seed = round * 1000003;
        const count = await run(n, seed, expectedObj);
        assert.eq(count, n, "iterations");
        assert.eq(results.length, n, "suspensions");
        checkRepeat(instance.exports.memory, n, seed, results, `repeat round ${round}`);
    }
}

// --- nested --------------------------------------------------------------------------------------------------------

const recursiveWat = `
(module
  (import "env" "s" (func $s (param i32) (result i32)))
  (func $rec (export "rec") (param $n i32) (result i32)
    (local $before i32) (local $k i64)
    (local.set $k (i64.mul (i64.extend_i32_u (local.get $n)) (i64.const 0x100000001)))
    (if (i32.eqz (local.get $n)) (then (return (call $s (i32.const 0)))))
    (local.set $before (call $s (local.get $n)))
    (i32.add
      (i32.add (local.get $before) (call $rec (i32.sub (local.get $n) (i32.const 1))))
      (i32.add (call $s (i32.add (local.get $n) (i32.const 1000)))
               (i32.wrap_i64 (i64.shr_u (local.get $k) (i64.const 32))))))
)`;

async function testNestedDepth() {
    let calls = 0;
    const instance = await instantiate(recursiveWat, {
        env: {
            s: new WebAssembly.Suspending(async function (v) {
                calls++;
                await null;
                return v * 2;
            }),
        },
    });
    const rec = WebAssembly.promising(instance.exports.rec);
    for (let depth of [0, 1, 5, 20, 60]) {
        calls = 0;
        // rec(n) = 2n + rec(n - 1) + 2(n + 1000) + n; rec(0) = 0.
        let expected = 0;
        for (let n = 1; n <= depth; n++)
            expected += 2 * n + 2 * (n + 1000) + n;
        assert.eq(await rec(depth), expected, `recursive suspensions at depth ${depth}`);
        assert.eq(calls, 1 + 2 * depth, `suspension count at depth ${depth}`);
    }
}

const chainWat = `
(module
  (import "env" "inner" (func $inner (param i32) (result i32)))
  (func (export "run") (param $level i32) (result i32)
    (local $keep i64)
    (local.set $keep (i64.extend_i32_u (i32.mul (local.get $level) (i32.const 77))))
    (i32.add (call $inner (local.get $level)) (i32.wrap_i64 (local.get $keep))))
)`;

async function testNestedContexts() {
    let run;
    let order = [];
    const instance = await instantiate(chainWat, {
        env: {
            // At levels > 0 the wrapped function starts another promising() call (which itself suspends) and hands
            // its promise back, so this suspension resolves only after the inner one resumed and finished.
            inner: new WebAssembly.Suspending(function (level) {
                order.push(`enter ${level}`);
                if (level == 0)
                    return new Promise(resolve => setTimeout(() => { order.push("leaf"); resolve(1); }, 0));
                return run(level - 1).then(v => { order.push(`resume ${level}`); return v * 10; });
            }),
        },
    });
    run = WebAssembly.promising(instance.exports.run);
    // run(l) = 10 * run(l - 1) + 77l; run(0) = 1.
    for (let level of [0, 1, 2, 3]) {
        order = [];
        let expected = 1;
        for (let l = 1; l <= level; l++)
            expected = expected * 10 + 77 * l;
        assert.eq(await run(level), expected, `nested JSPI contexts, ${level} deep`);
        assert.eq(order.length, 2 * level + 2, `nested order ${order}`);
        assert.eq(order[level + 1], "leaf", `nested order ${order}`);
    }
}

// --- exceptions ----------------------------------------------------------------------------------------------------

const exceptionsWat = `
(module
  (import "env" "maybe" (func $maybe (param i32) (result i32)))
  (tag $tag (export "tag") (param i32))
  (func (export "loop") (param $n i32) (result i32)
    (local $i i32) (local $sum i32) (local $caught i32) (local $keep i64)
    (local.set $keep (i64.const 0x5555aaaa5555))
    (block $done
      (loop $loop
        (br_if $done (i32.ge_u (local.get $i) (local.get $n)))
        (try
          (do
            (local.set $sum (i32.add (local.get $sum) (call $maybe (local.get $i)))))
          (catch_all
            (local.set $caught (i32.add (local.get $caught) (i32.const 1)))))
        (local.set $keep (i64.add (local.get $keep) (i64.const 1)))
        (local.set $i (i32.add (local.get $i) (i32.const 1)))
        (br $loop)))
    (if (i64.ne (local.get $keep) (i64.add (i64.const 0x5555aaaa5555) (i64.extend_i32_u (local.get $n))))
      (then unreachable))
    (i32.add (i32.mul (local.get $caught) (i32.const 100000)) (local.get $sum)))
  (func (export "noCatch") (param $v i32) (result i32)
    (call $maybe (local.get $v)))
  (func (export "throwAfter") (param $v i32) (result i32)
    (local $r i32)
    (local.set $r (call $maybe (local.get $v)))
    (throw $tag (i32.add (local.get $r) (i32.const 1))))
)`;

async function testExceptions() {
    const instance = await instantiate(exceptionsWat, {
        env: {
            // i % 4: 0 suspends and resolves, 1 throws synchronously (the entry returns normally with the exception
            // pending), 2 suspends and rejects (thrown into the resumed frames), 3 resolves after a timeout.
            maybe: new WebAssembly.Suspending(function (i) {
                switch (i % 4) {
                case 0: return Promise.resolve(i);
                case 1: throw new Error(`sync ${i}`);
                case 2: return Promise.reject(new Error(`async ${i}`));
                case 3: return new Promise(resolve => setTimeout(() => resolve(i), 0));
                }
            }),
        },
    }, { exceptions: true });
    const loop = WebAssembly.promising(instance.exports.loop);
    for (let n of [1, 2, 4, 9, 64]) {
        let caught = 0, sum = 0;
        for (let i = 0; i < n; i++) {
            if (i % 4 == 1 || i % 4 == 2)
                caught++;
            else
                sum += i;
        }
        assert.eq(await loop(n), caught * 100000 + sum, `exceptions loop of ${n}`);
    }

    const noCatch = WebAssembly.promising(instance.exports.noCatch);
    for (let k = 0; k < 20; k++) {
        const v = 4 * k + 1 + (k & 1);
        let error = null;
        try {
            await noCatch(v);
        } catch (e) {
            error = e;
        }
        assert.truthy(error instanceof Error, "rejection");
        assert.eq(error.message, `${(v % 4) == 1 ? "sync" : "async"} ${v}`, "rejection reason");
        assert.eq(await noCatch(4 * k), 4 * k, "a suspension after a rejection");
    }

    const throwAfter = WebAssembly.promising(instance.exports.throwAfter);
    for (let k = 0; k < 10; k++) {
        let error = null;
        try {
            await throwAfter(4 * k + 3);
        } catch (e) {
            error = e;
        }
        assert.truthy(error instanceof WebAssembly.Exception, "a Wasm exception after a resumption");
        assert.truthy(error.is(instance.exports.tag), "its tag");
        assert.eq(error.getArg(instance.exports.tag, 0), 4 * k + 4, "its payload");
    }

    // Outside promising(): the entry finds no JSPI context and returns normally with a SuspendError pending.
    for (let k = 0; k < 10; k++) {
        let error = null;
        try {
            instance.exports.noCatch(0);
        } catch (e) {
            error = e;
        }
        assert.truthy(error instanceof WebAssembly.SuspendError, `SuspendError outside promising(): ${error}`);
        assert.eq(await noCatch(8), 8, "a suspension after a SuspendError");
    }
}

// --- gc ------------------------------------------------------------------------------------------------------------

const gcWat = `
(module
  (import "env" "hold" (func $hold (param externref i32) (result externref)))
  (func (export "run") (param $obj externref) (param $id i32) (result i32)
    (local $back externref) (local $twice externref)
    (local.set $back (call $hold (local.get $obj) (local.get $id)))
    (local.set $twice (call $hold (local.get $back) (i32.add (local.get $id) (i32.const 100000))))
    (if (i32.eqz (ref.is_null (local.get $twice))) (then nop) (else unreachable))
    (local.get $id))
)`;

async function testGC() {
    let pending = [];
    const instance = await instantiate(gcWat, {
        env: {
            hold: new WebAssembly.Suspending(function (obj, id) {
                // Garbage, and a collection with the Wasm frames below this one about to be evacuated.
                let junk = [];
                for (let k = 0; k < 200; k++)
                    junk.push({ k, s: "x".repeat(k & 15) });
                if ((id & 7) == 0)
                    fullGC();
                else if ((id & 7) == 1)
                    edenGC();
                return new Promise(resolve => pending.push({ resolve, obj, id }));
            }),
        },
    });
    const run = WebAssembly.promising(instance.exports.run);
    const total = 150;
    let objects = new Map();
    let finished = [];
    for (let id = 0; id < total; id++) {
        // Held only by the suspended frames (and the map, to check identity).
        const obj = { id, payload: new Array(16).fill(id) };
        objects.set(id, obj);
        finished.push(run(obj, id));
    }
    // Resolve in a scrambled order, collecting between batches. Each object comes back as the next call's argument,
    // so its identity is checked when the second suspension sees it.
    let rounds = 0;
    while (pending.length) {
        const batch = pending.splice(0, pending.length);
        for (let k = batch.length - 1; k > 0; k--) {
            const j = (k * 7919 + rounds) % (k + 1);
            [batch[k], batch[j]] = [batch[j], batch[k]];
        }
        for (const { resolve, obj, id } of batch) {
            const base = id >= 100000 ? id - 100000 : id;
            assert.eq(obj, objects.get(base), `externref ${base} across a suspension`);
            assert.eq(obj.payload[15], base, `externref ${base} contents`);
            resolve(obj);
            if ((id % 16) == 0)
                fullGC();
        }
        edenGC();
        await new Promise(resolve => setTimeout(resolve, 0));
        fullGC();
        rounds++;
    }
    const ids = await Promise.all(finished);
    for (let id = 0; id < total; id++)
        assert.eq(ids[id], id, `run ${id} result`);
    assert.eq(rounds >= 2, true, "two suspensions each");
}

await testRepeat();
await testNestedDepth();
await testNestedContexts();
await testExceptions();
await testGC();
