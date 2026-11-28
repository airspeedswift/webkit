// The Swift parser keeps at most two released parse arenas of at most 1 MB for later parses (ParsedRootSwift.swift).
// Parse sources whose arenas fall on both sides of that size, in both orders, with failing parses between them and
// three functions from separate parses alive and called after every parse, so a reused arena never changes code.

function assert(b, message) {
    if (!b)
        throw new Error("bad: " + message);
}

// A function body of about `length` characters that sums 1..count, with nested functions compiled at their first call.
function source(count) {
    let parts = ["let s = 0;"];
    for (let i = 1; i <= count; ++i)
        parts.push("s += (function f" + i + "(x) { return x + " + (i - 1) + "; })(1);");
    parts.push("return s;");
    return parts.join("\n");
}

function expected(count) {
    return count * (count + 1) / 2;
}

// About 55 characters per statement, and an expression node per three characters: 50 and 200 make arenas well
// under a megabyte, 4000 (about 220 KB of source) one well over it.
const counts = [50, 200, 4000, 3, 4000, 50, 200];

let alive = [];
for (let round = 0; round < 2; ++round) {
    for (let count of counts) {
        let f = new Function(source(count));
        assert(f() === expected(count), "new Function " + count);
        assert(eval("(function() {" + source(count) + "})()") === expected(count), "eval " + count);

        try {
            eval(source(count) + " ) syntax error");
            assert(false, "no syntax error " + count);
        } catch (e) {
            assert(e instanceof SyntaxError, "syntax error " + count);
        }

        alive.push({ f, count });
        if (alive.length > 3)
            alive.shift();
        for (let { f, count } of alive)
            assert(f() === expected(count), "alive " + count);
    }
}
