# WebKit main vs swift-experiments-main: A/B performance analysis (December 2026)

Status: in progress; numbers in §3 are filled from the latest phase.

## 1. What was compared

| Arm | Source | Build |
|---|---|---|
| **base** | WebKit `main` at `8295e0aeab3e` (Nov 30), the merge base of `swift-experiments-main` | `WebKitBuild/wk-base/WebKitBuild/Release` |
| **exp** | `bench-experiments` = `swift-experiments-main` + 5 island folds (CSS selectors, CSS Typed OM, RenderLayer rest, WebsiteDataStore, JSC bytecompiler tx4) + 4 dev-compiler adaptations + fold fixes + the perf fixes in §5 | `WebKitBuild/Release` |

Same compilers for both arms (local toolchain: swift main + 5 fixes, clang from `shrinkwrap-unreachable-restore-pred`), same CMake options (`USE_LD_LLD=OFF` on base to match ld64), Release, arm64, M5 Ultra.

**Toolchain confound found and fixed:** the toolchain's stdlib had been built with `SWIFT_STDLIB_ASSERTIONS=TRUE`, which compiles `_internalInvariant` checks into every inlined stdlib body in client code (e.g. a nil-check trap in `Span.subscript(unchecked:)`, which then stopped inlining in JSC's JSON parser). Release toolchains don't do this. Rebuilt with `SWIFT_STDLIB_ASSERTIONS=FALSE`; all numbers below are after that. Effect: JSON.parse 4.8 → 3.0 ms (base 2.1); other benchmarks moved 0.3–2 points.

**Harness constraint:** GUI apps cannot run in this machine's agent sandbox (RunningBoard refuses launches; windowed apps are killed), and `run-benchmark` needs PyPI and GitHub. So the browser benchmarks run in **DumpRenderTree** (WebKitLegacy: same WebCore and JavaScriptCore, single process, no WebKit2 UI/network processes) and JetStream runs in the **jsc** shell (its `cli.js`). Consequences: WebKit2-only islands (WebsiteDataStore) are not exercised; absolute scores differ from MiniBrowser/Safari; relative WebCore/JSC differences are representative. Benchmarks are offline copies: Speedometer 2.1 (in-tree `d0bce574`; Speedometer 3 was never in tree), StyleBench (`b5b5118`), JetStream 3 (WebKit's in-tree copy before `5a731a3e0e3d`, Jun 2026), WebKit `PerformanceTests` suites. Tooling: `WebKitBuild/bench/` (`abheadless.py`, `abcompare.py`, `bucketprof.py`, `callsin.py`, `callers.py`); `abrun.py` runs the real browser protocol when a GUI is available.

## 2. Method

Each run is a fresh process per arm, arms interleaved with alternating order per round; Welch t on per-run means (`abcompare.py`). Gaps are decomposed with `sample` profiles bucketed by subsystem and by language (`bucketprof.py`), scaled to ms per iteration; Swift-implemented `@cxx @implementation` functions (which carry C++ names) are identified from the Swift object files' symbols. Hypotheses are checked with deterministic counters (`window.internals`), machine-code inspection (`callsin.py`: size and call targets of a function), microbenchmarks, and where cheap, by fixing the code and re-measuring.

## 3. Results

(filled from phase 3)

## 4. Gap analysis

### 4.1 Style and selector matching (Speedometer, StyleBench, html-parser) — the largest gap

- **Sorting matched rules**: Swift's `sort(by:)` is a stable merge/insertion sort; C++ used `std::sort` (introsort). The comparator is a total order (rule positions unique), so stability is worthless. Microbenchmark: 1103 vs 636 ns (n=24), 2670 vs 1340 ns (n=64). **Fixed** (unstable insertion+quicksort over `MutableSpan`): StyleBench −8.4% → −4.8%; the Swift sort is now faster than the C++ one (34.9 vs 49.3 ms/iter in StyleBench), because the C++ comparator was a non-inlined function pointer.
- **Element access through a handle table**: the island does not hold `Element` references in Swift; every element is interned into a global 262,144-slot `ElementCursorTable` (`CSSSelectorDOMAccessors.h`) that refs it, computes ~20 flags, and `RELEASE_ASSERT(isMainThread())` on a miss; every DOM read goes through `targetElement()` (generation-checked table load). Per candidate rule, matching goes Swift loop → Swift `collectorMatchPostBloomJITCandidate` → C++ `ElementRuleCollectorFacade::checkRuleFast` → compiled selector, plus `facadeCommitStep`; C++ called the compiled selector directly from `ruleMatches`. StyleBench: facade/interop ≈ +17 ms/iter. Cause: the interop/ownership model (avoiding foreign-reference retain/release and unsafe pointers in Swift), not Swift codegen — the candidate loop itself is clean (no retain/release, no exclusivity checks, one bounds check, same 4-hash bloom test as C++).
- **Structural pseudo-classes** (`:nth-of-type` etc.): each sibling step copies a `QualifiedName` (`elementTagQNameCopy`, a refcount round trip) and goes through the cursor table; C++ compared by reference. ≈ +7 ms/iter StyleBench.
- **Per-element value-semantics costs**: `ElementPassState` holds a `WTF.AtomString?`, so it is non-trivial and every copy goes through an out-of-line `initializeWithCopy` value witness (0.46 ms/iter Vanilla); `InlineArray(repeating:)` zero-fills workspaces per call (0.39 ms/iter); copy-on-write uniqueness checks in `appendMatchedRuleOverflow`.
- **Offsetting win**: the Swift collector allocates far less: malloc −34 ms/iter in StyleBench.
- Style work is identical (same number of elements resolved and invalidation traversals: `internals.lastStyleUpdateSize`, `styleInvalidationTraversalCount`), so none of this is extra work.

### 4.2 JSON.parse (JetStream json-parse-inspector; Speedometer's localStorage)

728,399 sink callbacks per parse of the 7.3 MB payload; the gap (0.9 ms/parse after the stdlib fix) is ≈ 1.2 ns ≈ 5 cycles per callback. The Swift lexer/parser calls a C++ `JSONParseSink` for every token; its methods are declared in the header but defined out of line in `LiteralParserSwiftFacade.cpp` (their `ALWAYS_INLINE` only helps C++ callers), each re-derives state through `static_cast` of `this`, `RELEASE_ASSERT`s invariants the parser already guarantees, and takes `std::span`s rebuilt from Swift `Span`s. In C++ the same work was inlined into one `parseRecursively` with state in registers. Strategy: make the hot sink methods inline in the header (Swift's Clang importer can then inline them), drop the redundant per-call asserts, pass offsets not spans.

### 4.3 BigInt (bigint-noble-*, paillier, bigdenary)

Inner multiply loops are instruction-for-instruction equivalent to the C++ (≈10 instructions per digit step); the costs are per call, which dominate at ~6 digits (381-bit): heavier prologues and bounds/overflow checks in the outer loops (multiplySpecialLow 244 vs 172 instructions), an `inout MutableSpan` base reload per outer iteration, extra call layers on add/sub (C++ `absoluteSub` → Swift `jsBigIntSubDigits` → `subSchoolbook` → `subtractAndReturnBorrow`), and `cachedModBarrett` zero-filling a 776-byte `[97 of UInt64]` scratch on every call (3.6% of the benchmark in `memset`). Strategy: `@inline(always)` on the small-operand paths, hoist checks, size scratch to need (or uninitialized).

### 4.4 JS code load (parser + bytecompiler islands)

Bytecode is identical to the C++ generator's (dumped and diffed), so steady-state JS is unaffected. Lexing was split across non-inlined functions: C++ `Lexer::parseIdentifier` is `ALWAYS_INLINE`; the Swift equivalents were `@inline(never)` and inliner-declined, and `@inline(__always)` is only a heuristic when caller and callee both exceed 64 SIL blocks. **Fixed** with `@inline(always)`: first-inspector-code-load −7.5% → −5.9%, multi-inspector-code-load −8.0% → −4.5%. Remaining: parser expression helpers not inlined (+3%), a new per-function C++ callback `JSParseState::recordCachedFunction` (+3%).

### 4.5 Frame creation (iframe-append-remove −16%)

The Swift media-query island evaluates every query through `QueryEvaluationFacade::extraFlags`, which computes all environment flags eagerly, including `screenIsMonochrome` → SkyLight `SLDisplayUsesForceToGray`, which `stat`s the home directory: 6.5 of the 18.8-point gap. C++ only evaluates the features a query names. Plus per-document Swift rule-feature-set construction with Swift `Dictionary` (resizing, seeded hashing), Swift class deinits, and runtime generic-metadata lookups in `ContiguousArray` allocation.

### 4.6 RenderLayer (Speedometer +1.25 ms/iter)

Spread over many functions; two systematic Swift costs: (a) borrowing foreign-reference parameters are copied (`let x = copy param`, a retain/release pair per call) — partly forced by a compiler bug (SIL verifier rejects upcasting a borrowed foreign reference: `mem/swift-silgen-upcast-moveonly-borrowing-frt`); (b) reads of C++ foreign-reference-type fields from Swift get dynamic exclusivity checks (`swift_beginAccess`), ≈1% of Speedometer Vanilla. `-enforce-exclusivity=unchecked` would remove them but hits a compiler bug (false lifetime errors on `for` over C++ containers: `mem/swift-enforce-exclusivity-unchecked-cxx-for-in-lifetime-error`). Another handle table (`RenderLayer::fromOwnerHandle`) adds indirection.

### 4.7 Not causes (checked and excluded)

- Extra style/invalidation work: identical counts.
- Microarchitecture: whole-run IPC is equal or higher in exp; the gap is extra instructions (+12.6% instructions, +11% cycles, Vanilla-ES2015).
- Unchanged C++ code: identical machine code in both arms; per-function sample differences there are redistribution/noise (total C++ +1%).
- Asserts in imported C++: Swift's Clang importer gets `-Xcc -DNDEBUG` (but `-Xcc -O2` vs `-O3` for C++).
- Bytecode quality: identical.

## 5. Fixes made during the analysis (branch `bench-experiments`)

| Commit | Change | Effect |
|---|---|---|
| `0f9b8568cf31` | Selector collector: unstable sort for overflow matched rules | StyleBench −8.4% → −4.8% |
| `bfef021c2a3d` | JSC lexer: `@inline(always)` identifier lexing | code-load −7.5/−8.0% → −5.9/−4.5% |

## 6. Strategy, by expected value

(filled at the end)
