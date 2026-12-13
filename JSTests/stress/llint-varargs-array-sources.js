//@ runDefault("--useJIT=0")
//@ runDefault

// Varargs calls whose source is a JSArray with Int32 or Contiguous storage, copy-on-write or not, or an arguments
// object, must pass exactly the source's elements; holes must still be read through the prototype chain, and other
// sources (Double storage, ArrayStorage, Array subclasses, array-likes) must behave the same as before. A JSArray
// reaches call_varargs through apply, construct_varargs through an inlined Reflect.construct, and
// super_construct_varargs through a default derived constructor (whose rest parameter is the source). A spread in
// source code (f(...x), new C(...x), super(...x)) passes the result of op_spread (a JSCellButterfly) instead.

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

function viaApply(array) {
    return collect.apply(null, array);
}

function thisViaApply(self, array) {
    return function() { return [this, arguments.length]; }.apply(self, array);
}

function viaSpread(...args) {
    return collect(...args);
}

class Collector {
    constructor() {
        this.args = Array.prototype.slice.call(arguments);
    }
}

function viaConstruct(...args) {
    return new Collector(...args).args;
}

class Derived extends Collector {
    constructor(...args) {
        super(...args);
    }
}

function viaSuperConstruct(array) {
    return new Derived(...array).args;
}

// A default derived constructor: super_construct_varargs from its rest parameter, a JSArray.
class DefaultDerived extends Collector { }

function viaDefaultDerived(array) {
    return new DefaultDerived(...array).args;
}

// An inlined Reflect.construct: construct_varargs from the array itself.
function viaReflectConstruct(array) {
    return Reflect.construct(Collector, array).args;
}

function forwardArguments() {
    return collect.apply(null, arguments);
}

// The parameters themselves (a copied hole would be the empty value, which a [[Get]] on the arguments object hides).
function secondIs(a, b, c) {
    return b === secondExpected;
}
let secondExpected;
class SecondChecker {
    constructor(a, b) {
        this.ok = b === secondExpected;
    }
}
class DerivedSecondChecker extends SecondChecker {
    constructor(...args) {
        super(...args);
    }
}
class DefaultDerivedSecondChecker extends SecondChecker { }
function secondViaSpread(...args) {
    return secondIs(...args);
}
function checkSecond(array, expected, what) {
    secondExpected = expected;
    assert(secondIs.apply(null, array), what + " apply parameter");
    assert(secondViaSpread(...array), what + " spread parameter");
    assert(new DerivedSecondChecker(...array).ok, what + " super construct parameter");
    assert(new DefaultDerivedSecondChecker(...array).ok, what + " default derived parameter");
    assert(Reflect.construct(SecondChecker, array).ok, what + " Reflect.construct parameter");
}

function check(array, expected, what) {
    if (expected.length >= 2)
        checkSecond(array, expected[1], what);
    shouldBeArgs(viaApply(array), expected, what + " apply");
    shouldBeArgs(viaSpread(...array), expected, what + " spread");
    shouldBeArgs(viaConstruct(...array), expected, what + " construct");
    shouldBeArgs(viaSuperConstruct(array), expected, what + " super construct");
    shouldBeArgs(viaDefaultDerived(array), expected, what + " default derived");
    shouldBeArgs(viaReflectConstruct(array), expected, what + " Reflect.construct");
    shouldBeArgs(forwardArguments(...array), expected, what + " arguments");
}

let object = { };
let symbol = Symbol("s");

for (let iteration = 0; iteration < 2000; ++iteration) {
    // Int32 storage, every short length.
    for (let length = 0; length < 10; ++length) {
        let array = [];
        for (let i = 0; i < length; ++i)
            array.push(i * 3 + iteration);
        check(array, array.slice(), "int32 " + length);
    }
    // Contiguous storage of mixed values.
    let mixed = [object, "x", symbol, null, undefined, true, 1.5, -0, iteration];
    check(mixed, [object, "x", symbol, null, undefined, true, 1.5, -0, iteration], "contiguous");
    // Copy-on-write literals (Int32 and Contiguous).
    check([1, 2, 3], [1, 2, 3], "cow int32");
    check(["a", "b"], ["a", "b"], "cow contiguous");
    // Double storage (the C++ pieces).
    check([1.5, 2.5, 3.5], [1.5, 2.5, 3.5], "double");
    // Holes read as undefined through a sane prototype chain.
    let holes = [1, , 3];
    check(holes, [1, undefined, 3], "hole");
    let trailing = [1, 2];
    trailing.length = 4;
    check(trailing, [1, 2, undefined, undefined], "trailing holes");
    // The `this` value and the argument count with an apply.
    let r = thisViaApply(object, [1, 2, 3, 4]);
    assert(r[0] === object && r[1] === 4, "this / count");
    // An Array subclass and an array-like (the C++ pieces).
    class MyArray extends Array { }
    let sub = MyArray.from([7, 8, 9]);
    shouldBeArgs(viaApply(sub), [7, 8, 9], "subclass apply");
    shouldBeArgs(viaApply({ length: 2, 0: "p", 1: "q" }), ["p", "q"], "array-like apply");
    shouldBeArgs(viaApply(undefined), [], "undefined apply");
    shouldBeArgs(viaApply(null), [], "null apply");
    // ArrayStorage.
    let storage = [1, 2, 3];
    Object.defineProperty(storage, 5, { value: 6, writable: true, configurable: true, enumerable: true });
    shouldBeArgs(viaApply(storage), [1, 2, 3, undefined, undefined, 6], "array storage apply");
    shouldBeArgs(viaReflectConstruct(sub), [7, 8, 9], "subclass Reflect.construct");
    shouldBeArgs(viaReflectConstruct(storage), [1, 2, 3, undefined, undefined, 6], "array storage Reflect.construct");
}

// A hole after Array.prototype gets an indexed property: the value comes from the prototype.
Array.prototype[1] = "from prototype";
for (let iteration = 0; iteration < 200; ++iteration)
    check([0, , 2], [0, "from prototype", 2], "prototype hole");
delete Array.prototype[1];

// A getter on the prototype runs for a hole, once per read, in order.
let reads = 0;
Object.defineProperty(Array.prototype, 2, { get() { ++reads; return "getter"; }, configurable: true });
for (let iteration = 0; iteration < 200; ++iteration) {
    shouldBeArgs(viaApply([0, 1, , 3]), [0, 1, "getter", 3], "prototype getter");
    shouldBeArgs(viaReflectConstruct([0, 1, , 3]), [0, 1, "getter", 3], "prototype getter Reflect.construct");
}
assert(reads === 400, "getter reads " + reads);
delete Array.prototype[2];

// Too many arguments throws as before.
let big = [];
for (let i = 0; i < 0x100001; ++i)
    big.push(i);
let threw = false;
try {
    viaApply(big);
} catch (e) {
    threw = e instanceof RangeError;
}
assert(threw, "too many arguments");
threw = false;
try {
    viaReflectConstruct(big);
} catch (e) {
    threw = e instanceof RangeError;
}
assert(threw, "too many arguments Reflect.construct");
