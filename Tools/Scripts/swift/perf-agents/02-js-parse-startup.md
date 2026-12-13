# Agent 2 — JavaScript parse/startup cost (parser and bytecompiler islands)

Read `00-shared-briefing.md` first. Every script on every page is parsed, so this matters beyond its benchmark weight.

## What is measured (jsc, after the lexer fix in `bfef021c2a3d`)

- JetStream 3: first-inspector-code-load −4.5..−5.9%, multi-inspector-code-load −4.5..−8%, octane-code-load −12%
  (noisy, CV 5–15%). Startup sub-scores of otherwise-equal tests lose too: Air Startup −9.6%, gbemu −3.8%,
  mandreel −5.8%, proxy-mobx −5.8% (their Average scores are equal).
- Bytecode is identical to the C++ generator's (dumped with `jsc --dumpGeneratedBytecodes=true` and diffed, ids masked):
  steady-state JS is not affected. The gap is parse + bytecode generation time.
- Profile of first-inspector-code-load (`~/src/webkit/WebKitBuild/bench/mb/prof-js.sh ... first-inspector-code-load`): Swift ≈ 78 units replaced
  C++ ≈ 73; lexer 45.3 (C++) vs 49.8 (Swift) before the fix; parser ≈ 22 vs ≈ 26; new C++ callback
  `JSC::JSParseState::recordCachedFunction` ≈ 3; malloc −3.

## Root cause as understood

1. Lexer: C++ `Lexer::parseIdentifier` was `ALWAYS_INLINE`; the Swift equivalents were out of line. Fixed for
   `lexIdentifierStartingAtCursor` / `parseIdentifierAfterKeywordProbe` (`Source/JavaScriptCore/parser/LexerIdentifiers.swift`)
   with `@inline(always)` (`@inline(__always)` is ignored above 64 blocks — see `mem/swift-inliner-huge-caller-trap`).
   Check what else stays out of line in `Lexer.lexWithoutClearingLineTerminator` (`callsin.py`).
2. Parser: C++ inlines `parseBinaryExpression`, `parsePrimaryExpression` etc. into `parseAssignmentExpression` /
   `parseMemberExpression`; the Swift specializations keep them as separate functions (recursive descent, huge callers).
3. `JSParseState::recordCachedFunction` (and `findCachedFunction`, `collectFreeVariables`): C++ facade calls made per
   function from Swift; compare with how the C++ parser recorded the source-provider cache entries inline.

## Your task

Find and fix (prototype) the remaining parse/startup gap: inlining decisions in the lexer and parser (which helpers
C++ inlined that Swift does not — compare the C++ parser in the base worktree `WebKitBuild/wk-base/Source/JavaScriptCore/parser/`),
the per-function callback, and any interop crossings per token or per node (`ParserEntry.swift`, `JSParseFacade`).
Measure with `abheadless.py jsc --suite js3 --test first-inspector-code-load --test multi-inspector-code-load
--test octane-code-load --test Air` (6+ rounds; octane-code-load is noisy) and a deterministic parse microbenchmark
(e.g. `jsc` timing `new Function(source)` or `checkSyntax`-style parsing of the inspector sources in `bench/js3`).
Watch compile time and code size when forcing inlining (report both).

Acceptance: code-load gap reduced and the residual attributed (lexer / parser / facade / other), with measurements.
