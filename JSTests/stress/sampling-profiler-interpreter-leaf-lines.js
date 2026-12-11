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
}
