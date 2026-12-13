// Parse deeply nested programs as whole top-level programs with the default stack limit. An indirect eval builds the
// full syntax tree for the top level, so this covers the frames of the expression and statement parsers at depth, not
// only the syntax checker that parses function bodies lazily.

var a = 1, b = 2, c = 3, x;

const shapes = [
    ["(", "1", ")"],
    ["[", "1", "]"],
    ["x = { a: ", "1", " }"],
    ["{ ", "", " }"],
    ["x = function () { return ", "1", " }"],
    ["- ", "1", ""],
    ["a ? b : ", "c", ""],
    ["if (a) ", "b", ""],
];

function nest([open, innermost, close], depth) {
    return open.repeat(depth) + innermost + close.repeat(depth) + ";\n";
}

function run(source, description) {
    try {
        (0, eval)(source);
    } catch (e) {
        throw new Error("bad: " + description + ": " + e);
    }
}

for (let depth of [90, 100, 200, 400]) {
    for (let shape of shapes)
        run(nest(shape, depth), JSON.stringify(shape[0]) + " at depth " + depth);
}

run(shapes.map((shape) => nest(shape, 200)).join(""), "every shape at depth 200");
