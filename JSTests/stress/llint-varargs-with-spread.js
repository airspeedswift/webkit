//@ runDefault("--useJIT=0")
//@ runDefault

// Calls with spread arguments mixed with ordinary ones (call_varargs_with_spread), and a single spread of a value that
// is not a rest parameter (call_varargs of op_spread's result), must pass every element in order, whatever the
// spread's source: arrays of each storage kind, holes, strings, Sets, Maps, arguments objects and user iterables.

function assert(b, m) {
    if (!b)
        throw new Error("bad: " + m);
}

function shouldBeArgs(actual, expected, what) {
    assert(actual.length === expected.length, what + ": length " + actual.length + " !== " + expected.length);
    for (let i = 0; i < expected.length; ++i)
        assert(Object.is(actual[i], expected[i]), what + ": [" + i + "] " + String(actual[i]) + " !== " + String(expected[i]));
}

function collect() {
    return Array.prototype.slice.call(arguments);
}

function three(a, b, c) {
    return [a, b, c, arguments.length];
}

function mixed(x, y) {
    return collect(1, ...x, 2, ...y, 3);
}

function leading(x) {
    return collect(...x, "end");
}

function trailing(x) {
    return collect("start", ...x);
}

function single(x) {
    return collect(...x);
}

function method(object, x) {
    return object.m(0, ...x);
}

function* generate(n) {
    for (let i = 0; i < n; ++i)
        yield "g" + i;
}

let object = { m() { return [this, ...arguments]; } };

for (let iteration = 0; iteration < 2000; ++iteration) {
    for (let length = 0; length < 8; ++length) {
        let x = [];
        for (let i = 0; i < length; ++i)
            x.push(i + iteration);
        let y = x.map((v) => "s" + v);
        shouldBeArgs(mixed(x, y), [1].concat(x, [2], y, [3]), "mixed " + length);
        shouldBeArgs(leading(x), x.concat(["end"]), "leading " + length);
        shouldBeArgs(trailing(y), ["start"].concat(y), "trailing " + length);
        shouldBeArgs(single(y), y.slice(), "single " + length);
    }
    shouldBeArgs(mixed([1.5, 2.5], [true, null, undefined]), [1, 1.5, 2.5, 2, true, null, undefined, 3], "double and contiguous");
    shouldBeArgs(mixed([1, , 3], [, "b"]), [1, 1, undefined, 3, 2, undefined, "b", 3], "holes");
    shouldBeArgs(mixed("ab", new Set(["s1", "s2"])), [1, "a", "b", 2, "s1", "s2", 3], "string and set");
    shouldBeArgs(leading(new Map([[1, 2]]).keys()), [1, "end"], "map keys");
    shouldBeArgs(single(generate(3)), ["g0", "g1", "g2"], "generator");
    shouldBeArgs(trailing(generate(2)), ["start", "g0", "g1"], "generator trailing");
    (function() { shouldBeArgs(leading(arguments), ["a1", "a2", "end"], "arguments"); })("a1", "a2");
    (function() { "use strict"; shouldBeArgs(leading(arguments), ["b1", "end"], "strict arguments"); })("b1");
    shouldBeArgs(single([1, 2, 3]), [1, 2, 3], "copy-on-write literal");
    shouldBeArgs(three(...[7, 8], 9), [7, 8, 9, 3], "parameters");
    shouldBeArgs(three(...[], ...[7], ...[8, 9, 10]), [7, 8, 9, 4], "parameters with empty spread");
    let r = method(object, [5, 6]);
    assert(r[0] === object && r[1] === 0 && r[2] === 5 && r[3] === 6 && r.length === 4, "this");
}

// Too many arguments throws.
let big = [];
for (let i = 0; i < 0x100001; ++i)
    big.push(i);
let threw = false;
try {
    leading(big);
} catch (e) {
    threw = e instanceof RangeError;
}
assert(threw, "too many arguments");
