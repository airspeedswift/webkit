# Agent 3 — JSON.parse: per-token Swift→C++ sink callbacks

Read `00-shared-briefing.md` first. The best payoff per unit of effort: one contained subsystem, ~30–40% slower
`JSON.parse` for every input size.

## What is measured

- JetStream 3 json-parse-inspector −32% (Average), consistently.
- Microbenchmark `~/src/webkit/WebKitBuild/bench/mb/jsonparse.js` (7.3 MB inspector payload; run both arms with `sh ~/src/webkit/WebKitBuild/bench/mb/ab.sh jsonparse.js 3`,
  which also prints instructions/cycles): base 2.1 ms/parse, exp 3.0 ms/parse (it was 4.8 before the stdlib-assertions
  fix; see `mem/swift-asserts-stdlib-perf-confound`).
- Profile (`~/src/webkit/WebKitBuild/bench/mb/prof.sh <arm> ~/src/webkit/WebKitBuild/bench/mb/jsonparse-long.js 8 out.sample`, then `bucketprof.py ... 2.1 ... 3.0 --by both`):
  base: one inlined `LiteralParser::parseRecursively` 1.85 ms/parse. exp: Swift `JSONParser.parseEntry` 0.93 + C++ sink
  callbacks 1.65 (`cachedStringValue` 0.68, `consumeCachedKey` 0.42, `beginObject`/`endObject` 0.35, `int32Value` 0.09, ...).
- 728,399 callbacks per parse (`~/src/webkit/WebKitBuild/bench/mb/count.js`); the 0.9 ms gap ≈ 1.2 ns ≈ 5 cycles per callback.

## Root cause as understood

`Source/JavaScriptCore/runtime/LiteralParserSwift.swift` (generic over a `Sink` protocol) calls the C++
`JSC::JSONParseSink<CharType, sinkMode>` (`LiteralParserSwiftTypes.h`) once per token. Its methods are declared in
the header but defined out of line in `LiteralParserSwiftFacade.cpp` (`ALWAYS_INLINE_LAMBDA` there only helps C++
callers in that file), so Swift cannot inline them. Each call re-derives state via `static_cast` of `this`
(`StateFor<...>`), `RELEASE_ASSERT`s invariants the parser already guarantees (frame kind, mode, bounds), and some take
`std::span`s rebuilt from Swift `Span`s. C++ did the same work inline with state in registers.

## Your task

Prototype ways to remove the per-token crossing cost and measure each:
- Move the hot sink methods (and what they need of the state class) into a header as inline functions so Swift's
  Clang importer inlines them (check with `callsin.py` that the calls disappear from the Swift `parseEntry`/`parseRecursively`).
- Remove or hoist redundant `RELEASE_ASSERT`s (argue each one's safety: what guarantees the invariant on the Swift side).
- Pass offsets/lengths instead of `std::span`; batch where natural (e.g. a run of primitive values).
- Re-check the remaining Swift-side costs in `parseEntry` (bounds checks, `UniqueArray.append` for the container stack —
  61 calls in the hot function earlier — `Span` subscripts now inline after the stdlib fix).
Correctness: run the JSON tests (`~/src/webkit/JSTests/stress/*json*`, `JSTests/es6`/`test262` JSON cases if present) with
both builds' `jsc`.

Acceptance: microbenchmark and json-parse-inspector gap measured before/after each step; residual attributed.
