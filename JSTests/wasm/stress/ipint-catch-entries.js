//@ skip if !$isSIMDPlatform
//@ runDefaultWasm()
//@ runDefaultWasm("--useWasmIPInt=1", "--useBBQJIT=0", "--useOMGJIT=0")
//@ runDefaultWasm("--useWasmIPInt=1", "--useBBQJIT=0", "--useOMGJIT=0", "--useWasmFastMemory=0")

// The IPInt's six catch entries, each reached in several ways: a legacy catch with a tag (payloads of every scalar
// type and v128 on top of a live operand stack and locals), catch_all, rethrow from a nested catch two and three try
// levels deep, delegate, and try_table's catch, catch_ref (then throw_ref), catch_all and catch_all_ref. Throws come
// from the same function, from calls several frames deep, from JS imports (a WebAssembly.Exception with a Wasm tag,
// and a JS Error that only catch_all sees), and pass through JS frames between two Wasm frames. After each catch the
// handler reads memory that the throwing callee grew (the memory registers must be reloaded), calls further (sp must
// be the handler's), and keeps its locals. The run lines pin the IPInt with fast memory and with bounds checks, and
// run the default tiers.

import { instantiate } from "../wabt-wrapper.js"
import * as assert from "../assert.js"

const common = `
  (import "js" "throwTag" (func $jsThrowTag (param i32)))
  (import "js" "throwError" (func $jsThrowError))
  (import "js" "callBack" (func $jsCallBack (param i32 i32)))
  (memory (export "memory") 1)
  (tag $eI (export "eI") (param i32))
  (tag $eM (export "eM") (param i32 i64 f32 f64))
  (tag $eV (param v128 i32))
  (tag $e0 (export "e0"))
  (global $gI32 (export "gI32") (mut i32) (i32.const 0))
  (global $gI64 (export "gI64") (mut i64) (i64.const 0))
  (global $gF32 (export "gF32") (mut f32) (f32.const 0))
  (global $gF64 (export "gF64") (mut f64) (f64.const 0))

  ;; throws $eI(v) from n frames below
  (func $throwDeep (export "throwDeep") (param $n i32) (param $v i32)
    (local $pad i64)
    (local.set $pad (i64.const 77))
    (if (i32.eqz (local.get $n)) (then (throw $eI (local.get $v))))
    (call $throwDeep (i32.sub (local.get $n) (i32.const 1)) (local.get $v)))

  ;; grows the memory by a page, writes v at the start of the new page, then throws $eI(v) from n frames below
  (func $growAndThrow (param $n i32) (param $v i32)
    (local $old i32)
    (local.set $old (memory.grow (i32.const 1)))
    (i32.store (i32.mul (local.get $old) (i32.const 65536)) (local.get $v))
    (global.set $gI32 (local.get $old))
    (call $throwDeep (local.get $n) (local.get $v)))

  (func $throwMulti (param $n i32) (param $v i32)
    (if (i32.eqz (local.get $n))
      (then (throw $eM (local.get $v) (i64.mul (i64.extend_i32_u (local.get $v)) (i64.const 1000000007))
                       (f32.add (f32.convert_i32_s (local.get $v)) (f32.const 0.5))
                       (f64.add (f64.convert_i32_s (local.get $v)) (f64.const 0.25)))))
    (call $throwMulti (i32.sub (local.get $n) (i32.const 1)) (local.get $v)))

  (func $throwE0 (param $n i32)
    (if (i32.eqz (local.get $n)) (then (throw $e0)))
    (call $throwE0 (i32.sub (local.get $n) (i32.const 1))))

`

// The legacy exception instructions (try, catch, catch_all, rethrow, delegate): ipint_catch_entry and
// ipint_catch_all_entry. A module may not mix them with try_table.
const legacyWat = `(module
${common}
  (func (export "legacyCatch") (param $v i32) (param $d i32) (result i32)
    (local $a i32) (local $b i64) (local $c f64)
    (local.set $a (i32.const 1000))
    (local.set $b (i64.const 20000))
    (local.set $c (f64.const 0.5))
    i32.const 7
    try (result i32)
      local.get $d
      local.get $v
      call $growAndThrow
      i32.const -1
    catch $eI
      ;; the payload, plus what the callee stored at the start of the page it grew
      global.get $gI32
      i32.const 65536
      i32.mul
      i32.load
      i32.add
    end
    i32.add
    local.get $a
    i32.add
    (i32.wrap_i64 (local.get $b))
    i32.add
    (i32.trunc_f64_s (f64.mul (local.get $c) (f64.const 4)))
    i32.add)

  ;; 2. legacy catch of a four-value payload
  (func (export "legacyCatchMulti") (param $v i32) (param $d i32) (result i32)
    i32.const 3
    try (result i32)
      local.get $d
      local.get $v
      call $throwMulti
      i32.const -1
    catch $eM
      global.set $gF64
      global.set $gF32
      global.set $gI64
      global.set $gI32
      i32.const 11
    end
    i32.add)

  ;; 3. legacy catch of a v128 payload
  (func (export "legacyCatchV128") (param $v i32) (result i32)
    try (result i32)
      (throw $eV (i32x4.splat (local.get $v)) (i32.const 5))
    catch $eV
      local.set $v
      i32x4.extract_lane 3
      local.get $v
      i32.add
    end)

  ;; 4. legacy catch_all, of a Wasm exception from depth and of a JS Error
  (func (export "legacyCatchAll") (param $d i32) (param $fromJS i32) (result i32)
    (local $x i32)
    (local.set $x (i32.const 40))
    try (result i32)
      local.get $fromJS
      if
        call $jsThrowError
      else
        local.get $d
        call $throwE0
      end
      i32.const -1
    catch_all
      i32.const 2
    end
    local.get $x
    i32.add)

  ;; 5. rethrow from a nested catch: the inner catch rethrows the outer catch's exception (depth 1, then 2)
  (func (export "rethrowDepth") (param $v i32) (param $d i32) (result i32)
    try (result i32)
      try
        local.get $d
        local.get $v
        call $throwDeep
      catch $eI
        drop
        try
          i32.const 0
          i32.const 99
          call $throwDeep
        catch $eI
          drop
          try
            call $jsThrowError
          catch_all
            rethrow 2
          end
        end
      end
      i32.const -1
    catch $eI
    end)

  (func (export "rethrowCatchAll") (param $d i32) (result i32)
    try (result i32)
      try
        local.get $d
        call $throwE0
      catch_all
        try
          i32.const 0
          i32.const 5
          call $throwDeep
        catch $eI
          drop
          rethrow 1
        end
      end
      i32.const -1
    catch $e0
      i32.const 77
    end)

  ;; 6. delegate to the enclosing try
  (func (export "delegate") (param $v i32) (param $d i32) (result i32)
    try (result i32)
      try
        local.get $d
        local.get $v
        call $throwDeep
      delegate 0
      i32.const -1
    catch $eI
      i32.const 1
      i32.add
    end)

  ;; 7. try_table catch with a payload, an operand below the block
  (func (export "jsTagLegacy") (param $v i32) (result i32)
    try (result i32)
      local.get $v
      call $jsThrowTag
      i32.const -1
    catch $eI
    end)

  (func (export "nonMatching") (param $v i32) (param $d i32) (result i32)
    try (result i32)
      try (result i32)
        local.get $d
        local.get $v
        call $throwDeep
        i32.const -1
      catch $e0
        i32.const -2
      end
    catch $eI
      ;; a call from the handler: throws and catches again below
      try (result i32)
        i32.const 3
        local.get $v
        call $throwDeep
        i32.const -3
      catch $eI
        i32.const 1
        i32.add
      end
      i32.add
    end)

  ;; 14. a catch in each of n recursive frames; only the innermost catches, the others see its result
  (func $recur (export "recur") (param $n i32) (result i32)
    (local $keep i32)
    (local.set $keep (i32.mul (local.get $n) (i32.const 3)))
    try (result i32)
      local.get $n
      i32.eqz
      if
        i32.const 2
        i32.const 1000
        call $throwDeep
      end
      local.get $n
      i32.const 1
      i32.sub
      call $recur
    catch $eI
    end
    local.get $keep
    i32.add)
)`

// try_table: ipint_table_catch_entry, ipint_table_catch_ref_entry, ipint_table_catch_all_entry and
// ipint_table_catch_allref_entry.
const tableWat = `(module
${common}
  (func (export "tableCatch") (param $v i32) (param $d i32) (result i32)
    (local $a i32)
    (local.set $a (i32.const 300))
    i32.const 7
    block $h (result i32)
      try_table (catch $eI $h)
        local.get $d
        local.get $v
        call $growAndThrow
      end
      i32.const -1
      return
    end
    global.get $gI32
    i32.const 65536
    i32.mul
    i32.load
    i32.add
    i32.add
    local.get $a
    i32.add)

  (func (export "tableCatchMulti") (param $v i32) (param $d i32) (result i32)
    block $h (result i32 i64 f32 f64)
      try_table (catch $eM $h)
        local.get $d
        local.get $v
        call $throwMulti
      end
      i32.const -1
      return
    end
    global.set $gF64
    global.set $gF32
    global.set $gI64
    global.set $gI32
    i32.const 12)

  ;; 8. try_table catch_ref: the payload and the exnref, which throw_ref rethrows to an outer catch
  (func (export "tableCatchRef") (param $v i32) (param $d i32) (result i32)
    (local $p i32) (local $x exnref)
    block $outer (result i32)
      try_table (catch $eI $outer)
        block $h (result i32 exnref)
          try_table (catch_ref $eI $h)
            local.get $d
            local.get $v
            call $throwDeep
          end
          unreachable
        end
        local.set $x
        local.set $p
        local.get $x
        throw_ref
      end
      unreachable
    end
    local.get $p
    i32.add)

  ;; 9. try_table catch_all, of a Wasm exception and of a JS Error
  (func (export "tableCatchAll") (param $d i32) (param $fromJS i32) (result i32)
    block $h
      try_table (catch_all $h)
        local.get $fromJS
        if
          call $jsThrowError
        else
          local.get $d
          call $throwE0
        end
      end
      i32.const -1
      return
    end
    i32.const 42)

  ;; 10. try_table catch_all_ref: the exnref of a JS Error, rethrown to JS (fromJS), or of $eI, rethrown to an outer
  ;; try_table catch
  (func (export "tableCatchAllRef") (param $v i32) (param $d i32) (param $fromJS i32) (result i32)
    block $outer (result i32)
      try_table (catch $eI $outer)
        block $h (result exnref)
          try_table (catch_all_ref $h)
            local.get $fromJS
            if
              call $jsThrowError
            else
              local.get $d
              local.get $v
              call $throwDeep
            end
          end
          i32.const -1
          return
        end
        throw_ref
      end
      unreachable
    end
    i32.const 1000
    i32.add)

  ;; 11. a WebAssembly.Exception thrown by JS with a Wasm tag, caught by a legacy catch and by try_table
  (func (export "jsTagTable") (param $v i32) (result i32)
    block $h (result i32)
      try_table (catch $eI $h)
        local.get $v
        call $jsThrowTag
      end
      i32.const -1
      return
    end)

  ;; 12. a Wasm exception passing through JS frames: Wasm -> JS -> Wasm (throwDeep), caught here
  (func (export "throughJS") (param $v i32) (param $d i32) (result i32)
    block $h (result i32)
      try_table (catch $eI $h)
        local.get $d
        local.get $v
        call $jsCallBack
      end
      i32.const -1
      return
    end
    i32.const 2
    i32.mul)

  ;; 13. a non-matching tag passes the inner catch; the outer one catches; then a call (sp must be the handler's)
)`

class JSError extends Error { }

async function make(wat) {
    let instance;
    instance = await instantiate(wat, {
        js: {
            throwTag(v) { throw new WebAssembly.Exception(instance.exports.eI, [v]); },
            throwError() { throw new JSError("from JS"); },
            callBack(d, v) { instance.exports.throwDeep(d, v); },
        }
    }, { exceptions: true, simd: true });
    return instance.exports;
}

const L = await make(legacyWat);
const T = await make(tableWat);

function checkGlobals(e, v) {
    assert.eq(e.gI32.value, v);
    assert.eq(e.gI64.value, BigInt(v) * 1000000007n);
    assert.eq(e.gF32.value, v + 0.5);
    assert.eq(e.gF64.value, v + 0.25);
}

function throwsJSError(f) {
    let caught = null;
    try {
        f();
    } catch (error) {
        caught = error;
    }
    assert.truthy(caught instanceof JSError);
    assert.eq(caught.message, "from JS");
}

const iterations = 300;
for (let i = 0; i < iterations; ++i) {
    const v = (i * 37) % 1000 + 1;
    const d = i % 7;

    // ipint_catch_entry
    assert.eq(L.legacyCatch(v, d), 7 + v + v + 1000 + 20000 + 2);
    assert.eq(L.legacyCatchMulti(v, d), 14);
    checkGlobals(L, v);
    assert.eq(L.legacyCatchV128(v), v + 5);
    assert.eq(L.rethrowDepth(v, d), v);
    assert.eq(L.delegate(v, d), v + 1);
    assert.eq(L.jsTagLegacy(v), v);
    assert.eq(L.nonMatching(v, d), 2 * v + 1);
    assert.eq(L.recur(d + 1), 1000 + 3 * (d + 1) * (d + 2) / 2);

    // ipint_catch_all_entry
    assert.eq(L.legacyCatchAll(d, 0), 42);
    assert.eq(L.legacyCatchAll(d, 1), 42);
    assert.eq(L.rethrowCatchAll(d), 77);

    // ipint_table_catch_entry
    assert.eq(T.tableCatch(v, d), 7 + v + v + 300);
    assert.eq(T.tableCatchMulti(v, d), 12);
    checkGlobals(T, v);
    assert.eq(T.jsTagTable(v), v);
    assert.eq(T.throughJS(v, d), 2 * v);

    // ipint_table_catch_ref_entry
    assert.eq(T.tableCatchRef(v, d), 2 * v);

    // ipint_table_catch_all_entry
    assert.eq(T.tableCatchAll(d, 0), 42);
    assert.eq(T.tableCatchAll(d, 1), 42);

    // ipint_table_catch_allref_entry
    assert.eq(T.tableCatchAllRef(v, d, 0), v + 1000);
    throwsJSError(() => T.tableCatchAllRef(v, d, 1));

    // a Wasm exception out through Wasm frames that do not catch it, and a JS one through a Wasm catch of a tag
    for (const e of [L, T]) {
        let passed = null;
        try {
            e.throwDeep(d, v);
        } catch (error) {
            passed = error;
        }
        assert.truthy(passed instanceof WebAssembly.Exception);
        assert.eq(passed.getArg(e.eI, 0), v);
    }
}
