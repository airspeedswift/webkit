# Agent 5 — RenderLayer: borrowed-reference copies, exclusivity checks, handle indirection

Read `00-shared-briefing.md` first. About 1–2% of Speedometer, and the patterns recur across every island that touches
C++ foreign reference types, so the findings generalize.

## What is measured

- Speedometer Vanilla-ES2015 (DRT): RenderLayer bucket +1.25 ms/iter, spread over many functions
  (`RenderLayer::updateTransform` +0.33, `setNeedsPositionUpdate` +0.26, `removeChildLinks`, `updateLayerPosition`,
  `recursiveUpdateLayerPositions`, `addChildLinks`, `scheduledFullRepaintCoversContentPaintedBy`, `updateLayerScrollableArea`,
  `RenderLayer::fromOwnerHandle` +0.1). Swift runtime +1.23 ms/iter, of which `swift_beginAccess` 0.89 — callers are
  mostly RenderLayer Swift and the selector collector (`callers.py ~/src/webkit/WebKitBuild/bench/mb/sv-exp.sample '^swift_beginAccess'`).

## Root cause as understood

1. **Copies of borrowed references.** Island code does `let x = copy borrowedParam` for `borrowing WebCore.RenderLayer` /
   `RenderLayerModelObject` parameters, costing a retain/release pair per call (seen in the disassembly of
   `RenderLayer::scheduledFullRepaintCoversContentPaintedBy`, `Source/WebCore/rendering/RenderLayerTree.swift:2176`).
   Partly forced by a compiler bug: calling an inherited base-class method on a borrowed derived foreign reference
   makes SILGen emit `upcast` on a `@moveOnly`-wrapped value, rejected by the SIL verifier
   (`mem/swift-silgen-upcast-moveonly-borrowing-frt`; the exp tree has `let renderer = copy renderer` workarounds in
   `RenderLayerModelObjectLayer.swift` and `RenderLayerCompositor.swift`). Self may also be retained in `@cxx
   @implementation` methods — check.
2. **Dynamic exclusivity checks on C++ fields.** Reads of fields of C++ foreign reference types from Swift call
   `swift_beginAccess` (read, untracked) like Swift class properties. `-enforce-exclusivity=unchecked` would remove them
   but fails to compile (false lifetime errors on `for` over C++ containers:
   `mem/swift-enforce-exclusivity-unchecked-cxx-for-in-lifetime-error`, 8-line repro in `~/src/webkit/WebKitBuild/bench/mb/excl2`).
3. **Handle indirection** (`RenderLayer::fromOwnerHandle`) similar to the selector cursor table.

## Your task

- Reduce the SIL verifier bug to a standalone repro (attempts that did NOT reproduce are listed in its memory note and are in ~/src/webkit/WebKitBuild/bench/mb/silrepro;
  try two inheritance levels, `-swift-version 6`, `-strict-memory-safety`, `SafeInteropWrappers`, `Lifetimes`, WMO), and
  if you can, fix it in the Swift compiler on a branch off `main` with a lit test (the swift checkout may not be writable
  from your sandbox — request write access to `~/src/swift/swift` naming this task, or record a precise diagnosis).
- Quantify per-call costs in RenderLayer: count retain/release and `swift_beginAccess` per hot function (`callsin.py`),
  remove copies that are not needed, and measure Speedometer.
- Evaluate whether dynamic exclusivity enforcement on C++ foreign-reference fields is required for soundness (C++ does
  not participate in Swift's exclusivity model) and what a compiler change (or the `-enforce-exclusivity=unchecked` bug
  fix) would buy across WebCore; measure with a hand-patched build if feasible.
- Look at `fromOwnerHandle` and other handle tables in the RenderLayer island.

Acceptance: RenderLayer's share of the Speedometer gap measured before/after; compiler issues reduced (and fixed or
precisely diagnosed); a recommendation for the islands' pattern for borrowed foreign references.
