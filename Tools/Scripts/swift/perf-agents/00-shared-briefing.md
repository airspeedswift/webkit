# Shared briefing for the Swift-vs-C++ performance agents (read first)

You are one of six agents, each closing one performance gap between WebKit `main` and the Swift
`swift-experiments-main` line. You plan and prototype in parallel; you share ONE WebKit build tree
and ONE machine, so follow the build/benchmark protocol below exactly. Work unattended: do not stop
for human input. Never contact git remotes or the network (no fetch/push/ls-remote, no GitHub, no PyPI).

The full analysis behind your task is in `~/src/webkit/Tools/Scripts/swift/SwiftVsCxx-AB-2026-12.md`
(read §1, §2 and your issue's section) and the store notes `mem/webkit-swift-ab-benchmark-dec-2026`,
`mem/swift-asserts-stdlib-perf-confound`, `mem/swift-inliner-huge-caller-trap`.

## The two arms (reference builds; treat as read-only)

| Arm | Source | Build dir |
|---|---|---|
| base | WebKit `main` @ `8295e0aeab3e` (worktree `~/src/webkit/WebKitBuild/wk-base`) | `~/src/webkit/WebKitBuild/wk-base/WebKitBuild/Release` |
| exp | branch `bench-experiments` in `~/src/webkit` | `~/src/webkit/WebKitBuild/Release` |

Both are built with the local toolchain (`~/src/swift/build/Ninja-RelWithDebInfoAssert`, stdlib now
built WITHOUT assertions — do not change that) and identical CMake options. The exp tree carries
`-Xfrontend -sil-verify-none` (asserts-only verifier failures, see `mem/swift-silgen-upcast-moveonly-borrowing-frt`).
The WebKitCocoaEntries target fails to build (a Clang module cycle from the WebsiteDataStore island); that is
expected and nothing below needs it — build named targets, not the default target.

## Environment facts that will save you hours

- GUI apps cannot run here (MiniBrowser, WebKitTestRunner, `open` are refused/killed). Browser benchmarks run in
  **DumpRenderTree** (WebKitLegacy, same WebCore/JSC, single process); JetStream runs in **jsc**.
- Harness and tools: `~/src/webkit/WebKitBuild/bench/`
  - `abheadless.py drt|jsc --arm base=<dir> --arm exp=<dir> --rounds N --out <dir> ...` — interleaved A/B runs.
    DRT pages: `bench/drt/...` (Speedometer = 2.1, StyleBench, PerformanceTests suites); jsc: `--suite js3 [--test name ...]`.
  - `abcompare.py [--all] [--filter REGEX] rows.tsv` — **negative better% = exp worse**; Welch t on per-run means.
  - Profiling: `~/src/webkit/WebKitBuild/bench/mb/prof-drt.sh <base|exp> <page> <warmup s> <sample s> <out.sample>` and
    `~/src/webkit/WebKitBuild/bench/mb/prof-js.sh <base|exp> <jetstream test> <warmup> <sample> <out>`; then
    `bucketprof.py <a.sample> <a ms/iter> <b.sample> <b ms/iter> [--by subsys|lang|both] [--top-in BUCKET]`,
    `callers.py <file.sample> <regex> [--depth N]`, `callsin.py <binary> '<demangled regex>' [--show-asm]`
    (function size + call targets from the disassembly). `~/src/webkit/WebKitBuild/bench/mb/swift-impl-cxx.txt` lists C++-named functions
    implemented in Swift (`@cxx @implementation`); regenerate after big changes (see the memory note).
  - DRT perf tests run only 5 iterations under DRT; for profiling use the copies in `bench/drt-prof/` (200 iterations)
    or the long variants (`drt/SBlong`, `drt/SpeedoVanilla`). `sample` collects nothing if the process already exited.
  - Wait for long jobs with `timeout N tail -n +1 -f LOG | grep -m1 PATTERN` (sleep-polling is blocked).
  - `@inline(__always)` is ignored when caller and callee both exceed 64 SIL blocks; use `@inline(always)`.
- Toolchain: `~/src/swift/build/Ninja-RelWithDebInfoAssert/swift-macosx-arm64/bin/{swiftc,swift-frontend}`,
  clang `.../llvm-macosx-arm64/bin/clang++`. Standalone Swift/C++ microbenchmarks are the fastest way to test an
  idea (example with a C++ module and a Swift client: `~/src/webkit/WebKitBuild/bench/mb/sort/`).

## Build and benchmark protocol (one tree, six agents)

1. **Prototype off-tree first.** Reductions, microbenchmarks, reading code and disassembly, and profiling the
   existing builds need no lock (profiling = light CPU; keep it short and never during someone's measurement run).
2. **Your own branch and worktree for edits.** `git -C ~/src/webkit worktree add --no-checkout WebKitBuild/wt-<you> bench-experiments`,
   then in it `git sparse-checkout set --no-cone '/*' '!*.pem' '!*.key' '!*.crt'` and `git checkout -b perf/<you>`
   (the sandbox refuses those file names). Commit there. Do not edit `~/src/webkit` itself.
3. **The shared tree is changed only under the lock**: `mkdir ~/src/webkit/WebKitBuild/.perf-lock` (fails if held);
   write who/what/when into `.perf-lock/owner`. Holding it, you may: `git -C ~/src/webkit checkout -B perf-try bench-experiments`,
   `git cherry-pick` your commits, `ninja -C ~/src/webkit/WebKitBuild/Release <targets>` (WebCore ≈2.5 min,
   JavaScriptCore ≈1.5 min; DRT needs WebCore, WebKitLegacy, JavaScriptCore), run your A/B, then **restore**:
   `git checkout bench-experiments`, rebuild the same targets, confirm `git status` clean, `rmdir`/`rm -r` the lock.
   Never leave the tree on `perf-try` or half-built. Keep a lock session under ~45 minutes; if a lock is older than
   2 hours and its owner's process is gone, note it in your report before breaking it.
4. **Measurements need a quiet machine**: only measure while holding the lock; no other builds or profiles then.
   At least 4 interleaved rounds; report better%, t, and CV; a change within noise is "no effect", not a win.
5. Before you finish, put a reusable note in the store (`swarmly_set mem/<topic>`): what you found, the evidence,
   what worked, what did not.

## What to hand back

A short report (in `~/src/webkit/Tools/Scripts/swift/perf-agents/report-<you>.md`): root cause as you now
understand it (with the evidence), the prototype(s) and measured effect, the recommended production fix and its
risks (safety, the islands' unsafety rules, Swift 6.5 floor compatibility), and anything you found that belongs
to another agent's issue. Your branch name and commits.
