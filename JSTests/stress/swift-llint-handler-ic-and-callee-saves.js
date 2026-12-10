//@ runDefault("--useSwiftLLIntHandlers=true", "--useSwiftLLIntHandlerIC=true", "--useBaselineJIT=false")
//@ runDefault("--useSwiftLLIntHandlers=true", "--useSwiftLLIntHandlerIC=true", "--forceOSRExitToLLInt=true")
"use strict";

// 1. Monomorphic own + out-of-line butterfly load via shared HandlerPropertyInlineCache
function mono(o) { return o.x + o.y + o.p10; }
const big = { a: 1, b: 2, c: 3, d: 4, e: 5, f: 6, g: 7, h: 8, x: 10, y: 20, p10: 30 };
for (let i = 0; i < 4000; i++) {
    if (mono(big) !== 60)
        throw new Error("mono failed");
}

// 2. Prototype load + watchpoint invalidation
const proto = { inherited: 42 };
const child = Object.create(proto);
function readProto(o) { return o.inherited; }
for (let i = 0; i < 2000; i++) {
    if (readProto(child) !== 42)
        throw new Error("proto pre failed");
}
proto.inherited = 99;
for (let i = 0; i < 2000; i++) {
    if (readProto(child) !== 99)
        throw new Error("proto post-watchpoint failed: " + readProto(child));
}

// 3. Missing property + later prototype definition (watchpoint invalidation)
const p2 = {};
const c2 = Object.create(p2);
function readMiss(o) { return o.missingProp; }
for (let i = 0; i < 1000; i++) {
    if (readMiss(c2) !== undefined)
        throw new Error("miss failed");
}
p2.missingProp = 777;
if (readMiss(c2) !== 777)
    throw new Error("miss watchpoint failed: " + readMiss(c2));

// 4. Polymorphic (4 structures)
function poly(o) { return o.val; }
const shapes = [
    { val: 1 },
    { a: 0, val: 2 },
    { a: 0, b: 0, val: 3 },
    { a: 0, b: 0, c: 0, val: 4 },
];
let ps = 0;
for (let i = 0; i < 8000; i++)
    ps += poly(shapes[i & 3]);
if (ps !== 20000)
    throw new Error("poly failed: " + ps);

// 5. Megamorphic (20 structures)
function mega(o) { return o.target; }
const many = [];
for (let k = 0; k < 20; k++) {
    const obj = {};
    for (let j = 0; j < k; j++)
        obj["pad" + j] = j;
    obj.target = k + 1;
    many.push(obj);
}
let ms = 0;
for (let i = 0; i < 10000; i++)
    ms += mega(many[i % 20]);
if (ms !== 105000)
    throw new Error("mega failed: " + ms);

// 6. JS getters (monomorphic & polymorphic) + throwing getter caught in LLInt with live FP/GPR values
const g1 = { _v: 5, get prop() { return this._v * 2; } };
const g2 = { pad: 1, _v: 9, get prop() { return this._v * 3; } };
const gThrow = { a: 1, b: 2, get prop() { throw new Error("boom"); } };
function readGetter(o, d1) {
    let keep = d1 * 1.5;
    try {
        return o.prop + keep;
    } catch (e) {
        return -100 + keep;
    }
}
for (let i = 0; i < 4000; i++) {
    if (readGetter(g1, 2.0) !== 13)
        throw new Error("g1 failed");
    if (readGetter(g2, 2.0) !== 30)
        throw new Error("g2 failed");
}
if (readGetter(gThrow, 4.0) !== -94)
    throw new Error("gThrow failed");

// 7. Proxy load + GC survival
const prox = new Proxy({ secret: 123 }, { get(t, k) { return t[k] + 1; } });
function readProxy(o) { return o.secret; }
for (let i = 0; i < 1000; i++) {
    if (readProxy(prox) !== 124)
        throw new Error("proxy failed");
    if (i === 500 && typeof fullGC === "function")
        fullGC();
}

// 8. Wide16 op_get_by_id (>256 locals)
let wideBody = "";
for (let i = 0; i < 270; i++)
    wideBody += "let l" + i + " = " + i + ";";
wideBody += "return o.wideProp + l269;";
const wideFn = new Function("o", wideBody);
for (let i = 0; i < 2000; i++) {
    if (wideFn({ wideProp: 100 }) !== 369 || wideFn({ extra: 1, wideProp: 200 }) !== 469)
        throw new Error("wide op_get_by_id HandlerIC failed");
}

// 9. Cross-tier x19..x28 and d8..d15 preservation across FTL/DFG/Baseline/LLInt + exception unwind + tail calls
function tco(n, acc) { return n === 0 ? acc : tco(n - 1, acc + n); }
if (tco(10000, 0) !== 50005000)
    throw new Error("tco failed");

function deepThrow(k, x) {
    let d1 = x * 1.125, d2 = x * 2.25, d3 = x * 3.5, d4 = x * 4.75;
    let d5 = d1 + d2, d6 = d3 + d4, d7 = d5 * 0.5, d8 = d6 * 0.25;
    if (k === 99999)
        throw { val: d1 + d2 + d3 + d4 + d5 + d6 + d7 + d8 };
    return d7 + d8;
}
function midCaller(k) {
    let a = k + 1, b = k + 2, c = k + 3, d = k + 4, e = k + 5, f = k + 6;
    let f1 = k * 0.5, f2 = k * 1.5, f3 = k * 2.5, f4 = k * 3.5;
    try {
        return deepThrow(k, 2.0) + a - k;
    } catch (err) {
        return err.val + (a + b + c + d + e + f - 6 * k) + (f1 + f2 + f3 + f4 - 8 * k);
    }
}
let acc = 0;
for (let i = 0; i <= 100000; i++)
    acc += midCaller(i);
if (acc !== 850075)
    throw new Error("deepThrow/midCaller acc mismatch: " + acc);
