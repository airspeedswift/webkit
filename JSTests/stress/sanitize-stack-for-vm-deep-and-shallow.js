//@ runDefault
//@ runNoJIT
//@ runDefault("--useJIT=0", "--collectContinuously=1")

// sanitizeStackForVM (VM.cpp) zeroes the stack between the stack top of the previous sanitize and the current one
// when the stack is shallower now. Every GC sanitizes, so GCs alternating between deep and shallow points of a
// recursion zero dead regions of many sizes and alignments (from a few words to far more than one 64-byte block, so
// both the store loop and the dc zva loop run). The zeroing must never reach the live frames above the stack pointer:
// every frame checks its own locals and arguments after each callee returns.

function check(actual, expected, what) {
    if (actual !== expected)
        throw new Error(what + ": expected " + expected + " but got " + actual);
}

function recurse(depth, gcAt, extra) {
    const object = { depth, extra, text: "d" + depth };
    const number = depth * 3 + 0.5;
    let result;
    if (!depth) {
        gc();
        result = 1;
    } else {
        if (depth === gcAt)
            gc();
        // Frames of two different sizes, so the stack tops of successive GCs differ by odd amounts.
        if (depth & 1)
            result = recurse(depth - 1, gcAt, extra + 1) + 1;
        else {
            const a = [depth, depth + 1, depth + 2, depth + 3];
            result = recurse(depth - 1, gcAt, extra + 2) + a[3] - a[2];
            check(a[0] + a[1] + a[2] + a[3], 4 * depth + 6, "array at depth " + depth);
        }
        if (depth === gcAt + 7)
            gc();
    }
    check(object.depth, depth, "object.depth");
    check(object.text, "d" + depth, "object.text");
    check(number, depth * 3 + 0.5, "number");
    check(typeof extra, "number", "extra");
    return result;
}

function shallow(round) {
    gc();
    return round;
}

const depths = [0, 1, 2, 3, 5, 8, 13, 40, 100, 300, 1000, 2000];
for (let round = 0; round < 3; ++round) {
    for (const depth of depths) {
        for (const gcAt of [0, depth >> 1, depth - 1]) {
            check(recurse(depth, gcAt, round), depth + 1, "recurse(" + depth + ", " + gcAt + ")");
            check(shallow(round), round, "shallow");
        }
    }
    // deep, then a little less deep, then shallow: dead regions that start inside the previous one.
    for (let depth = 2000; depth > 0; depth = (depth * 2 / 3) | 0) {
        check(recurse(depth, -100, round), depth + 1, "descending " + depth);
    }
    check(shallow(round), round, "shallow after descending");
}
