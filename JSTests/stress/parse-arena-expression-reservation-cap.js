// The Swift parser reserves room for one expression per three characters of source when a parse makes its first
// expression, but for at most 32,768 (ASTArena.maximumInitialExpressionCapacity), so only sources of more than 98,304
// characters are capped. Parse programs on both sides of that length, with expression counts on both sides of the
// cap (a capped parse that makes more grows), and check what each computes.
// Class expressions live in their own family of the arena: make several, before and after the growth, and read their
// names, inferred names, static members and heritage.

function assert(b, message) {
    if (!b)
        throw new Error("bad: " + message);
}

// `count` statements of six characters and two expressions each (`s+=1;\n`): 15000 is 90,000 characters and 30,000
// expressions, under the length and the cap; 20000 is 120,000 characters and 40,000 expressions, over both.
function sums(count, padding) {
    return "var s = 0;\n" + "/*" + " ".repeat(padding) + "*/\n" + "s+=1;\n".repeat(count) + "s;";
}

// About 120,000 characters with a few expressions: capped, and never grows.
function longString() {
    return "var t = '" + "x".repeat(120000) + "'; t.length;";
}

function classes(prefix) {
    return prefix + `
        class Base { constructor() { this.base = 1; } static name() { return "static"; } }
        let Anonymous = class { };
        let Named = class Inner extends Base { field = 2; };
        let instance = new Named();
        [Base.name(), Anonymous.name, Named.name, instance.base + instance.field, typeof class { }].join(",");
    `;
}

function calls() {
    return `
        function f(x) { return x + 1; }
        f.call(null, f.apply(null, [f.call(null, f.apply(null, [f.call(null, 1)]))]));
    `;
}

for (let round = 0; round < 2; ++round) {
    assert((0, eval)(sums(15000, 0)) === 15000, "15000 sums");
    assert((0, eval)(sums(20000, 0)) === 20000, "20000 sums");
    assert((0, eval)(sums(100, 100000)) === 100, "100 sums padded over the length");
    assert((0, eval)(longString()) === 120000, "long string");
    assert((0, eval)(sums(10, 0)) === 10, "10 sums");

    const expected = "static,Anonymous,Inner,3,function";
    assert((0, eval)(classes("")) === expected, "classes alone");
    assert((0, eval)(classes(sums(20000, 0) + "\n")) === expected, "classes after 20000 sums");
    assert((0, eval)(classes("'" + "y".repeat(120000) + "';\n")) === expected, "classes after a long string");

    assert((0, eval)(calls()) === 6, "nested call and apply");
}
