# Agent 6 — BigInt: per-call overhead and scratch zeroing

Read `00-shared-briefing.md` first. Niche on the web, but well isolated and a clean case study of Swift-vs-C++
numeric code.

## What is measured

- JetStream 3: bigint-noble-bls12-381 −20%, -secp256k1 −8%, -ed25519 −6%, bigint-paillier −6%, bigint-bigdenary −3%.
- Profile of bls12-381 (`~/src/webkit/WebKitBuild/bench/mb/prof-js.sh <arm> bigint-noble-bls12-381 3 10 out.sample`; normalize with
  `bucketprof.py ... 100 ... 125`), C++ → Swift per function:
  `multiplySchoolbook` 16.49 → 17.57, `multiplySpecialHigh` 14.82 → 17.13, `multiplySpecialLow` 14.04 → 17.81,
  `cachedMod` 7.17 → 10.16 (`cachedModBarrett` ×2 + `jsBigIntCachedMod`), add/sub path 8.38 → 15.7
  (`absoluteSub`/`absoluteAdd` → `jsBigIntSubDigits` → `subSchoolbook` → `subtractAndReturnBorrow`, ...), new
  `_platform_memset` 3.6 (all from `cachedModBarrett`).

## Root cause as understood

- Inner loops are instruction-for-instruction equivalent (≈10 instructions per digit step: two loads, umulh/mul,
  adds/adcs/cinc, loop control) — compare `~/src/webkit/WebKitBuild/bench/mb/msl-base.s` and `~/src/webkit/WebKitBuild/bench/mb/msl-exp.s`.
- Per-call costs dominate at ~6 digits (381 bits): heavier prologues with bounds/overflow checks
  (`multiplySpecialLow` 244 vs 172 instructions), an `inout MutableSpan` base-pointer reload per outer iteration,
  extra call layers on add/sub, and `cachedModBarrett`
  (`Source/JavaScriptCore/runtime/JSBigIntDigitsDivide.swift:1307`) zero-filling a `[97 of UInt64]` (776 bytes) scratch on
  every call where C++ used uninitialized storage.

## Your task

Prototype and measure: size the Barrett scratch to what the operands need (or initialize only what is read);
`@inline(always)` the small-operand layers (`jsBigIntSubDigits`/`subSchoolbook`/`subtractAndReturnBorrow`,
`jsBigIntAddDigits`/`addSchoolbook`, `jsBigIntMultiplyDigits`/`multiplyDigitsGeneral`/`multiplySingle`); hoist bounds checks
out of the outer loops (one check of the ranges up front, then unchecked access within the proven range — keep to the
islands' unsafety rules and justify each `unsafe`); avoid the `inout MutableSpan` reload (pass the base once).
Write a deterministic microbenchmark (a loop of 381-bit multiplies and modular reductions in `jsc`) for fast iteration,
then confirm with `abheadless.py jsc --suite js3 --test bigint-noble-bls12-381 --test bigint-noble-secp256k1
--test bigint-noble-ed25519 --test bigint-paillier --test bigint-bigdenary` (6 rounds). Correctness: `JSTests/stress/*bigint*`
with both builds.

Acceptance: per-test before/after; the residual attributed function by function.
