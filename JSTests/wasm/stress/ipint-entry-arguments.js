//@ skip if !$isSIMDPlatform
//@ runDefaultWasm()
//@ runDefaultWasm("--useWasmIPInt=1", "--useBBQJIT=0", "--useOMGJIT=0")
//@ runDefaultWasm("--useWasmIPInt=1", "--useBBQJIT=0", "--useOMGJIT=0", "--useWasmFastMemory=0")
//@ runDefaultWasm("--useWasmIPInt=1", "--useConcurrentJIT=0", "--thresholdForBBQOptimizeAfterWarmUp=40", "--thresholdForOMGOptimizeAfterWarmUp=200")
//@ runDefaultWasm("--useWasmIPInt=1", "--useWasmIPIntSIMD=0")
//@ runDefaultWasm("--useWasmIPInt=1", "--useBBQJIT=0", "--useOMGJIT=0", "--forceTrapAwareStackChecks=1")
//@ runDefaultWasm("--useWasmIPInt=1", "--forceTrapAwareStackChecks=1")

// The IPInt's function entry: every argument register and stack-passed argument lands in its local, the declared
// locals start at zero / null, the stack check throws a RangeError on deep recursion, and the entry and loop tier-up
// (with the JIT on) re-enter the JIT code with the arguments intact.
//
// - Functions of 0..26 parameters cycling through i32, i64, f32, f64, v128, externref and funcref, so that more
//   than eight go in general-purpose and in vector registers and the rest on the stack (including v128s on the
//   stack), each called from Wasm with constants and (those without v128) from JS. Each hashes its parameters in
//   order and checks its declared locals of every type are zero or null.
// - A recursive function with many parameters and locals, called twice so the second call's frames reuse the stack
//   the first call's frames dirtied (its locals are set non-zero before each recursive call): every frame checks its
//   locals were zero at entry and its parameters are intact after the call returns.
// - Unbounded recursion with many parameters and with a large frame: RangeError, and the instance still works.
// - A long loop in a many-parameter function (loop OSR into BBQ in the JIT run lines), and repeated calls (entry
//   tier-up through the prologue's counter). With --useWasmIPIntSIMD=0 every function using v128 tiers up at its
//   first entry: the IPInt's prologue jumps into the BBQ code with the arguments still in their registers and on
//   the stack.
// - With --forceTrapAwareStackChecks=1 every entry's stack check fails its fast test: the entry calls
//   ipint_extern_check_stack_and_vm_traps, which does not throw (short of real overflow), and the entry continues
//   from there (swift_ipint_entry_body in the Swift IPInt), so every check above runs through that path too.

import { instantiate } from "../wabt-wrapper.js"
import * as assert from "../assert.js"

const TYPES = ["i32", "i64", "f32", "f64", "v128", "externref", "funcref"];
const M64 = (1n << 64n) - 1n;
const PRIME = 1000003n;

function typeOf(n, i, withV128) {
    const types = withV128 ? TYPES : TYPES.filter(t => t != "v128");
    return types[(i * 3 + n) % types.length];
}

function i32Value(n, i) { return (Math.imul(n + 1, 0x9E3779B1) + Math.imul(i + 1, 0x85EBCA77)) | 0; }
function i64Value(n, i) { return BigInt.asIntN(64, (BigInt(n + 1) * 0x9E3779B97F4A7C15n + BigInt(i + 1) * 0xC2B2AE3D27D4EB4Fn) & M64); }
function f32Value(n, i) { return (i & 1 ? -1 : 1) * (n * 10 + i + 0.25); }
function f64Value(n, i) { return (n * 1000 + i) / 8 + 1e10 * (i & 1 ? -1 : 1); }
function v128Lanes(n, i) { const a = i64Value(n, i + 50); return [a, BigInt.asIntN(64, a ^ 0x5555AAAA5555AAAAn)]; }
function externValue(n, i) { return { id: n * 100 + i }; }
function funcIndex(n, i) { return (n + i) % 4; }

const f32Bits = (x) => { const b = new DataView(new ArrayBuffer(4)); b.setFloat32(0, x, true); return BigInt(b.getUint32(0, true)); };
const f64Bits = (x) => { const b = new DataView(new ArrayBuffer(8)); b.setFloat64(0, x, true); return b.getBigUint64(0, true); };

function mix(acc, v) { return (acc * PRIME + (v & M64)) & M64; }

function expectedHash(n, count, withV128) {
    let acc = 0n;
    for (let i = 0; i < count; ++i) {
        switch (typeOf(n, i, withV128)) {
        case "i32": acc = mix(acc, BigInt(i32Value(n, i) >>> 0)); break;
        case "i64": acc = mix(acc, i64Value(n, i)); break;
        case "f32": acc = mix(acc, f32Bits(f32Value(n, i))); break;
        case "f64": acc = mix(acc, f64Bits(f64Value(n, i))); break;
        case "v128": { const [a, b] = v128Lanes(n, i); acc = mix(mix(acc, a), b); break; }
        case "externref": acc = mix(acc, BigInt(n * 100 + i)); break;
        case "funcref": acc = mix(acc, BigInt(1000 + funcIndex(n, i))); break;
        }
    }
    return BigInt.asIntN(64, acc);
}

// Wasm: hash the parameters in order into $acc.
function hashParams(n, count, withV128) {
    let s = "";
    for (let i = 0; i < count; ++i) {
        const p = `(local.get ${i})`;
        let v;
        switch (typeOf(n, i, withV128)) {
        case "i32": v = `(i64.extend_i32_u ${p})`; break;
        case "i64": v = p; break;
        case "f32": v = `(i64.extend_i32_u (i32.reinterpret_f32 ${p}))`; break;
        case "f64": v = `(i64.reinterpret_f64 ${p})`; break;
        case "v128":
            s += `(local.set $acc (i64.add (i64.mul (local.get $acc) (i64.const ${PRIME})) (i64x2.extract_lane 0 ${p})))\n`;
            v = `(i64x2.extract_lane 1 ${p})`;
            break;
        case "externref": v = `(i64.extend_i32_u (call $extId ${p}))`; break;
        case "funcref": v = `(i64.extend_i32_u (call $funcId ${p}))`; break;
        }
        s += `(local.set $acc (i64.add (i64.mul (local.get $acc) (i64.const ${PRIME})) ${v}))\n`;
    }
    return s;
}

// Wasm: trap unless every declared local ($zi32 ... $zfunc) is zero / null.
const declareZeroLocals = `(local $zi32 i32) (local $zi64 i64) (local $zf32 f32) (local $zf64 f64) (local $zv128 v128)
    (local $zext externref) (local $zfunc funcref)`;
const checkZeroLocals = `
    (if (i32.or (i32.or (local.get $zi32) (i64.ne (local.get $zi64) (i64.const 0)))
                (i32.or (i32.reinterpret_f32 (local.get $zf32)) (i64.ne (i64.reinterpret_f64 (local.get $zf64)) (i64.const 0))))
      (then unreachable))
    (if (v128.any_true (local.get $zv128)) (then unreachable))
    (if (i32.eqz (ref.is_null (local.get $zext))) (then unreachable))
    (if (i32.eqz (ref.is_null (local.get $zfunc))) (then unreachable))`;
const dirtyZeroLocals = `
    (local.set $zi32 (i32.const -1)) (local.set $zi64 (i64.const -1)) (local.set $zf32 (f32.const -1))
    (local.set $zf64 (f64.const -1)) (local.set $zv128 (v128.const i64x2 -1 -1))
    (local.set $zext (global.get $someExtern)) (local.set $zfunc (ref.func $id0))`;

function argConst(n, i, withV128, t) {
    switch (t ?? typeOf(n, i, withV128)) {
    case "i32": return `(i32.const ${i32Value(n, i)})`;
    case "i64": return `(i64.const ${i64Value(n, i)})`;
    case "f32": return `(f32.const ${f32Value(n, i)})`;
    case "f64": return `(f64.const ${f64Value(n, i)})`;
    case "v128": { const [a, b] = v128Lanes(n, i); return `(v128.const i64x2 ${a} ${b})`; }
    case "externref": return `(table.get $externs (i32.const ${n * 100 + i}))`;
    case "funcref": return `(ref.func $id${funcIndex(n, i)})`;
    }
}

const MAXN = 26;
let funcs = "";
for (let n = 0; n <= MAXN; ++n) {
    for (const withV128 of [true, false]) {
        const name = `f${n}${withV128 ? "v" : "s"}`;
        const params = Array.from({ length: n }, (_, i) => typeOf(n, i, withV128)).join(" ");
        funcs += `
  (func $${name} (export "${name}") ${n ? `(param ${params})` : ""} (result i64)
    (local $acc i64) ${declareZeroLocals}
    ${checkZeroLocals}
    ${hashParams(n, n, withV128)}
    ${dirtyZeroLocals}
    (local.get $acc))
  (func (export "call_${name}") (result i64)
    (call $${name} ${Array.from({ length: n }, (_, i) => argConst(n, i, withV128)).join(" ")}))`;
    }
}

// rec: 10 i32, 10 f64, 10 v128 (some of each on the stack) plus the depth.
const REC_TYPES = [];
for (let i = 0; i < 10; ++i)
    REC_TYPES.push("i32", "f64", "v128");
const recParams = REC_TYPES.join(" ");
const recArgsFromLocals = REC_TYPES.map((t, i) => `(local.get ${i + 1})`).join(" ");
let recHash = "";
REC_TYPES.forEach((t, i) => {
    const p = `(local.get ${i + 1})`;
    const v = t == "i32" ? `(i64.extend_i32_u ${p})` : t == "f64" ? `(i64.reinterpret_f64 ${p})`
        : `(i64.xor (i64x2.extract_lane 0 ${p}) (i64x2.extract_lane 1 ${p}))`;
    recHash += `(local.set $acc (i64.add (i64.mul (local.get $acc) (i64.const ${PRIME})) ${v}))\n`;
});
const recInitialArgs = REC_TYPES.map((t, i) => argConst(7, i, true, t)).join(" ");

const loopyTypes = ["i32", "i64", "f32", "f64", "v128"];
const loopyParams = Array.from({ length: 20 }, (_, i) => loopyTypes[i % 5]).join(" ");
const loopyArgs = Array.from({ length: 20 }, (_, i) => argConst(3, i, true, loopyTypes[i % 5])).join(" ");

const wat = `
(module
  (import "js" "extId" (func $extId (param externref) (result i32)))
  (import "js" "someExtern" (global $someExtern externref))
  (type $ret (func (result i32)))
  (table $externs (export "externs") ${MAXN * 100 + 100} externref)
  (table $funcs 1 funcref)
  (elem declare func $id0 $id1 $id2 $id3)
  (func $id0 (export "id0") (result i32) (i32.const 1000))
  (func $id1 (export "id1") (result i32) (i32.const 1001))
  (func $id2 (export "id2") (result i32) (i32.const 1002))
  (func $id3 (export "id3") (result i32) (i32.const 1003))
  (func $funcId (param funcref) (result i32)
    (table.set $funcs (i32.const 0) (local.get 0))
    (call_indirect $funcs (type $ret) (i32.const 0)))
${funcs}

  ;; Every frame: its locals are zero at entry, then dirtied before the recursive call; its parameters and the hash
  ;; of them are the same after the call.
  (func $rec (export "rec") (param $depth i32) (param ${recParams}) (result i64)
    (local $acc i64) (local $after i64) ${declareZeroLocals}
    ${checkZeroLocals}
    ${recHash}
    ${dirtyZeroLocals}
    (if (local.get $depth)
      (then (drop (call $rec (i32.sub (local.get $depth) (i32.const 1)) ${recArgsFromLocals}))))
    (local.set $after (local.get $acc))
    (local.set $acc (i64.const 0))
    ${recHash}
    (if (i64.ne (local.get $acc) (local.get $after)) (then unreachable))
    (local.get $acc))
  (func (export "callRec") (param $depth i32) (result i64)
    (call $rec (local.get $depth) ${recInitialArgs}))

  ;; Unbounded recursion: many parameters, then a large frame.
  (func $deepArgs (export "deepArgs") (param $n i32) (param ${recParams}) (result i32)
    (i32.add (call $deepArgs (i32.add (local.get $n) (i32.const 1)) ${recArgsFromLocals}) (i32.const 1)))
  (func (export "callDeepArgs") (result i32)
    (call $deepArgs (i32.const 0) ${recInitialArgs}))
  (func $deepFrame (export "deepFrame") (param $n i32) (result i32)
    (local ${"v128 ".repeat(400)})
    (local.set 5 (i32x4.splat (local.get $n)))
    (i32.add (call $deepFrame (i32.add (local.get $n) (i32.const 1))) (i32x4.extract_lane 0 (local.get 5))))

  ;; A long loop over many parameters (loop OSR), the parameters read after it.
  (func $loopy (export "loopy") (param ${loopyParams} i32) (result i64)
    (local $i i32) (local $acc i64) ${declareZeroLocals}
    ${checkZeroLocals}
    (loop $l
      (local.set $acc (i64.add (local.get $acc) (i64.extend_i32_u (local.get $i))))
      (local.set $i (i32.add (local.get $i) (i32.const 1)))
      (br_if $l (i32.lt_u (local.get $i) (local.get 20))))
    (i64.add (local.get $acc)
      (i64.add (i64.add (i64.extend_i32_u (local.get 0)) (local.get 11))
        (i64.add (i64.add (i64x2.extract_lane 1 (local.get 4)) (i64x2.extract_lane 0 (local.get 19)))
          (i64.add (i64.reinterpret_f64 (local.get 18)) (i64.extend_i32_u (i32.reinterpret_f32 (local.get 17))))))))
  (func (export "callLoopy") (param $count i32) (result i64)
    (call $loopy ${loopyArgs} (local.get $count)))
)`;

function loopyExpected(count) {
    let acc = 0n;
    for (let i = 0; i < count; ++i)
        acc += BigInt(i);
    const v = (i) => {
        switch (loopyTypes[i % 5]) {
        case "i32": return BigInt(i32Value(3, i) >>> 0);
        case "i64": return i64Value(3, i) & M64;
        case "f32": return f32Bits(f32Value(3, i));
        case "f64": return f64Bits(f64Value(3, i));
        }
    };
    const lanes4 = v128Lanes(3, 4), lanes19 = v128Lanes(3, 19);
    const sum = acc + v(0) + v(11) + (lanes4[1] & M64) + (lanes19[0] & M64) + v(18) + v(17);
    return BigInt.asIntN(64, sum & M64);
}

async function test() {
    const someExtern = { id: -1 };
    const instance = await instantiate(wat, { js: { extId: (o) => o.id, someExtern } },
        { simd: true, reference_types: true });
    const e = instance.exports;
    for (let n = 0; n <= MAXN; ++n) {
        for (let i = 0; i < n; ++i)
            e.externs.set(n * 100 + i, externValue(n, i));
    }
    const idFuncs = [e.id0, e.id1, e.id2, e.id3];

    function jsArgs(n) {
        return Array.from({ length: n }, (_, i) => {
            switch (typeOf(n, i, false)) {
            case "i32": return i32Value(n, i);
            case "i64": return i64Value(n, i);
            case "f32": return f32Value(n, i);
            case "f64": return f64Value(n, i);
            case "externref": return externValue(n, i);
            case "funcref": return idFuncs[funcIndex(n, i)];
            }
        });
    }

    const recExpected = e.callRec(0);
    for (let iteration = 0; iteration < 60; ++iteration) {
        for (let n = 0; n <= MAXN; ++n) {
            assert.eq(e[`call_f${n}v`](), expectedHash(n, n, true), `call_f${n}v`);
            assert.eq(e[`call_f${n}s`](), expectedHash(n, n, false), `call_f${n}s`);
            assert.eq(e[`f${n}s`](...jsArgs(n)), expectedHash(n, n, false), `f${n}s from JS`);
        }
        // the same frames' stack, dirtied by the first call, reused by the second
        assert.eq(e.callRec(40), recExpected);
        assert.eq(e.callRec(40), recExpected);
    }

    for (let round = 0; round < 3; ++round) {
        assert.throws(() => e.callDeepArgs(), RangeError, "Maximum call stack size exceeded");
        assert.throws(() => e.deepFrame(0), RangeError, "Maximum call stack size exceeded");
        assert.eq(e.callRec(40), recExpected);
    }

    for (let iteration = 0; iteration < 30; ++iteration)
        assert.eq(e.callLoopy(iteration * 1000 + 7), loopyExpected(iteration * 1000 + 7));
    assert.eq(e.callLoopy(300000), loopyExpected(300000));
}

await assert.asyncTest(test());
