# Agent 1 — Style and selector matching: the cursor table and per-candidate facade calls

Read `00-shared-briefing.md` first. This is the largest gap: it is most of the Speedometer and StyleBench regressions,
and the style part of every page load.

## What is measured (DRT, after the sort fix in `0f9b8568cf31`)

- Speedometer 2.1 −5.1%, StyleBench −4.2% (exp worse). Speedometer Vanilla-ES2015: style/selectors were 8.1 of a
  13.2 ms/iter gap; the rule-matching core 4.84 → 9.36 ms/iter.
- StyleBench, per iteration: selector machinery ≈ +49 ms (C++ style 135.5 ms → C++ 58.5 + Swift 101 + `@cxx` impl 5.5 +
  Swift runtime 3 + other Swift 15.5), offset by malloc −34 ms (the Swift collector allocates much less — keep that).
- Groups (StyleBench ms/iter, base → exp): facade/interop 0 → 17.4; invalidation 0.7 → 9.9 (but C++ invalidation's
  matching cost shows up under the selector checker/JIT, so compare the whole style system); structural pseudo-classes
  3.0 → 10.2 (agent 1 owns these too); non-JIT selector checking 8.9 → 4.1 (Swift wins).
- Style work is identical (elements resolved, invalidation traversals: `bench/drt/StyleWork/*.html` with `internals`).

## Root cause as understood

1. **Element access through a global handle table.** Swift never holds `Element` references: every element is interned
   into `detail::g_cursorTable` (`Source/WebCore/css/CSSSelectorDOMAccessors.h`): 262,144 slots + a 4096-entry MRU;
   `internMiss` refs the element, computes ~20 flags with DOM queries and `RELEASE_ASSERT(isMainThread())`
   (`pthread_main_np` shows in profiles); every read goes through `ElementCursor::targetElement()`; scope end derefs all.
2. **Layers per candidate rule.** `collectorVisitCandidateSpan` (clean loop: no retain/release, no exclusivity checks,
   same 4-hash bloom test as C++) → Swift `collectorMatchPostBloomJITCandidate` → C++
   `ElementRuleCollectorFacade::checkRuleFast` → compiled selector; plus `facadeCommitStep`, `acquireRuleSetForVisit`,
   `elementSelectorQueryUInt32`, `disabledWord`. C++ `ElementRuleCollector::ruleMatches` called the compiled selector
   directly. ≈ 24 ms/iter of per-candidate overhead in StyleBench.
3. **Structural pseudo-classes** (`Source/WebCore/css/SelectorCheckerSwift.swift`, `countElementsOfTypeBefore/After`,
   `isFirstOfType`, ...): each sibling step calls `elementPreviousSibling` and `elementTagQNameCopy(sibling)` — a
   `QualifiedName` copy (refcount round trip) to compare it — and goes through the cursor table. C++ compared by reference.
4. **Value-semantics costs** in `Source/WebCore/style/ElementRuleCollectorSwift.swift`: `ElementPassState` holds a
   `WTF.AtomString?` so it is non-trivial; copies go through an out-of-line `initializeWithCopy` (0.46 ms/iter Vanilla;
   find where it is copied — signatures say `borrowing`/`inout`); `InlineArray(repeating:)` zero-fills the workspace per
   pass (0.39 ms/iter); COW uniqueness checks in `appendMatchedRuleOverflow`; `swift_beginAccess` from the collector.

## Your task

Plan and prototype how to remove the indirection while keeping the islands' safety rules (read the kit's
`UNSAFETY.md`/RULES for what Swift may hold: `~/src/atlas/swift-island-kit/`). Candidates to evaluate, roughly by payoff:
- Let the matching path take borrowed `Element` references (`borrowing WebCore.Element`, or a lifetime-bound non-owning
  reference) for the duration of one element's match instead of cursors; or pass cursors already resolved to pointers
  between steps (`internTraversal` exists) so the hot loop never hashes.
- Collapse `collectorMatchPostBloomJITCandidate` → `checkRuleFast` into one call per candidate span or per element,
  or make the facade methods inline in the header so Swift's Clang importer can inline them.
- Coarse C++ helpers for structural pseudo-classes (count siblings of a type by reference), or a reference comparison
  of tag names instead of `elementTagQNameCopy`.
- Make `ElementPassState` trivial (store the AtomString's identity, not the AtomString) and avoid per-pass zero-fill.
Measure each prototype with StyleBench and Speedometer in DRT (and `bench/drt-prof/CSS/*`), and profile with
`drt/SBlong` / `drt/SpeedoVanilla`. Note what the interop model would need (a compiler or importer feature) if a clean
fix is impossible today — that is a valid and valuable outcome.

Acceptance: a quantified plan; at least one prototype with a measured StyleBench/Speedometer effect; the residual gap
attributed.
