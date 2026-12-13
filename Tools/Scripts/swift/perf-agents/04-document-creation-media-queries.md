# Agent 4 — Document/iframe creation: eager media-query flags and per-document Swift setup

Read `00-shared-briefing.md` first. Likely a quick, large win on document and iframe creation.

## What is measured

- DRT `PerformanceTests/Parser/iframe-append-remove.html`: −16% runs/s (5652 → 4759).
- Profile (`bench/drt-prof/Parser/iframe-append-remove.html`, `~/src/webkit/WebKitBuild/bench/mb/prof-drt.sh <arm> <page> 2 6 out.sample`), gap ≈ 18.8%:
  - `stat` 6.5 points: `WebCore::screenIsMonochrome` → `SLDisplayUsesForceToGray` → `wait_for_user_home_dir` → `stat`,
    called from `WebCore::Style::QueryEvaluationFacade::extraFlags` ← `evaluateMQCompiledWithCallbacks` ←
    `MQ::MediaQueryEvaluator::evaluate` ← `RuleSetBuilder::MediaQueryCollector::pushAndEvaluate` and
    `RuleSet::evaluateDynamicMediaQueryRules`. Base never calls `screenIsMonochrome` on this test.
  - Swift runtime ≈ 6.7: `swift_release` from `SwiftRuleSetObject.deinit`, `FrozenScopeFeatures.deinit`; generic metadata
    lookups (`swift_getGenericMetadata` from `ContiguousArray` allocation).
  - Swift `Dictionary` work ≈ 2: `SwiftRuleFeatureSet.add` → `Dictionary.reserveCapacity` / `_copyOrMoveAndResize`,
    seeded `Hasher` (rule-feature sets built per document in Swift).
  - ObjC weak references +0.8.

## Root cause as understood

The Swift media-query island (`Source/WebCore/css/query/*Swift.swift`, the facade in C++) computes all environment
flags eagerly in `extraFlags` for every media query evaluated (including the UA style sheet's, for every new document),
and one flag costs a system call into SkyLight that stats the home directory. C++ evaluated only the features a query
names. The other items are per-document style setup that the Swift version does with heavier data structures.

## Your task

1. Make the expensive environment flags lazy (computed only when a query references them) or cached per
   document/page with correct invalidation (display changes, settings). Measure iframe-append-remove and check no
   media-query behavior changes (run the `LayoutTests/fast/media` and `LayoutTests/css3/media*` tests you can run in DRT;
   compare base vs exp output).
2. Then look at the per-document setup: rule-feature-set construction (reserve capacity up front, avoid rehash,
   cheaper hashing for pointer/integer keys, reuse across documents sharing the UA sheet), class allocation and
   teardown, unspecialized generic code paths that hit the metadata cache at runtime.
Also check whether other entry points evaluate media queries eagerly per element or per style change (Speedometer would
show it; ask agent 1 if you find selector-side costs).

Acceptance: iframe-append-remove gap measured before/after; each remaining contributor attributed.
