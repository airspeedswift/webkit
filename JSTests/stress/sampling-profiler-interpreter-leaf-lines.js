//@ skip if $architecture != "arm64" and $architecture != "x86_64"
//@ runDefault("--useJIT=0")

// With the JIT off, samples taken while the interpreter runs a loop with no calls must name the bytecode being
// executed, not the last call or slow path: they should spread over the loop's lines.

if (platformSupportsSamplingProfiler()) {
    load("./sampling-profiler/samplingProfiler.js", "caller relative");

    function hot(n) {
        let s = 0;
        for (let i = 0; i < n; i++) {
            s = (s + i * 3) | 0;
            s = (s ^ (i << 2)) | 0;
            s = (s - (i >> 1)) | 0;
        }
        return s;
    }

    let samplesByLine = new Map();
    let total = 0;
    for (let round = 0; round < 200 && total < 100; ++round) {
        for (let k = 0; k < 10; ++k)
            hot(200000);
        for (let trace of samplingProfilerStackTraces().traces) {
            let frame = trace.frames[0];
            // Only the interpreter's samples: with the JIT on, hot() soon runs in JIT code.
            if (!frame || frame.name !== "hot" || frame.category !== "LLInt")
                continue;
            samplesByLine.set(frame.line, (samplesByLine.get(frame.line) || 0) + 1);
            ++total;
        }
    }

    if (total >= 100 && samplesByLine.size < 3)
        throw new Error("samples in hot() cover " + samplesByLine.size + " line(s): " + JSON.stringify([...samplesByLine]));

    // The same for handlers with an inline fast path and a C slow path (typeof, typeof_is_object, new_object,
    // new_array, strcat): their samples must name their own lines too, here the typeof line, whose handlers never
    // call C, rather than the line of the last slow path taken (the delete, an allocator refill, a string's).
    const fastPathsLine = new Error().line + 1;
    function fastPaths(n, q, a, b, c) {
        let o, r, t, u, s;
        delete q.p;
        for (let i = 0; i < n; i++) {
            t = typeof a; t = typeof b; t = typeof c; t = typeof q; t = typeof a; t = typeof b; t = typeof c;
            u = typeof a == "object"; u = typeof q == "object"; u = typeof b == "object"; u = typeof c == "object";
            o = {}; o = {};
            r = [i, a, b];
            s = `${b}${b}`;
        }
        return t;
    }
    const typeofLine = fastPathsLine + fastPaths.toString().split("\n").findIndex(l => l.includes("t = typeof a;"));

    let fastPathsByLine = new Map();
    let fastPathsTotal = 0;
    samplingProfilerStackTraces();
    for (let round = 0; round < 200 && fastPathsTotal < 400; ++round) {
        for (let k = 0; k < 10; ++k)
            fastPaths(20000, { x: 1 }, 1.5, "str", null);
        for (let trace of samplingProfilerStackTraces().traces) {
            let frame = trace.frames[0];
            if (!frame || frame.name !== "fastPaths" || frame.category !== "LLInt")
                continue;
            fastPathsByLine.set(frame.line, (fastPathsByLine.get(frame.line) || 0) + 1);
            ++fastPathsTotal;
        }
    }

    if (fastPathsTotal >= 100 && (fastPathsByLine.get(typeofLine) || 0) < fastPathsTotal * 0.03)
        throw new Error("samples in fastPaths() name its typeof line " + (fastPathsByLine.get(typeofLine) || 0) + " time(s) of " + fastPathsTotal + ": " + JSON.stringify([...fastPathsByLine]));
}
