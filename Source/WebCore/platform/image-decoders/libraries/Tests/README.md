# WebCoreImageCodecLibraries: misuse catalogue

What a client of the layer cannot do, checked by `check-catalogue.py` (UNSAFETY.md, P, admission 4).

    check-catalogue.py --build <GTK build directory> [--results FILE] [--only SUBSTRING] [--keep]

Run it where the build is (it needs the build's `build.ninja`, `swiftc`, `clang`, and libz, libwebp, libwebpdemux, libavif,
libjxl and lcms2). It compiles the layer from the sources beside this directory with the build's Swift flags for the layer
plus `-strict-memory-safety -Werror StrictMemorySafety`, once at `-Onone` and once at `-O`, and exits non-zero on any mismatch.

| Directory | Each file | The tool checks |
|---|---|---|
| `misuse/` | a client with no `unsafe` that must not compile (`element-*`: a span of an element type other than `UInt8` and `UInt32` given to `convertToBGRA8` or `transform`); the header names the admission-3 item | it fails, and the errors contain the `// expected-error:` substring (against the fresh module and, when the build has built one, the built module) |
| `good/` | a positive control: what an island writes with each owner | it compiles |
| `traps/` | a program that must trap; `// shim:` links `shims/X.c`, which stands in for a library that lies, `// env:` sets the shim's mode | it dies by SIGILL or SIGTRAP (`// expect-signal:` lists others), with `// expect-stderr:` in its stderr (Debug) or `// expect-stderr-always:` (both builds), built at `-Onone` and at `-O` |
| `clean/` | a program that must exit 0 (the layer's behaviour where the C++ does not trap) | it exits 0 at both |

`Support/` holds fixtures compiled with every program.

## Traps: every `precondition` and `fatalError` in the layer

| Site | Program |
|---|---|
| `AVIFDecoder.convertToBGRA8` buffer size | `avif-buffer-too-small`, `-wide-elements` (and `clean/avif-buffer-exact`) |
| `ColorTransform.transform` whole 4-byte pixels (a `UInt8` span of 3 bytes; the other element types do not compile: `misuse/element-color-*`) | `color-transform-byte-count-uint8` |
| `ColorTransform.transform` fewer than 2^32 pixels (a span of 16 GiB or more) | none: reaching it needs a 16 GiB span; the trap is the layer's own `precondition`, before the conversion |
| `JXLDecoder.rewind`, `skipFrames` inside `withInput` | `jxl-rewind-in-with-input`, `jxl-skip-frames-in-with-input` |
| `JXLDecoder.skipFrames` negative count | `jxl-skip-frames-negative` |
| `JXLDecoder.withInput` nested; decoder replaced | `jxl-with-input-nested`, `jxl-with-input-decoder-replaced` |
| `RowSink.deliver` no context; no row closure | `jxl-row-callback-no-context`, `jxl-row-callback-outside-process-input` (shim) |
| `WebPDemuxer.frame(at:)` fragment outside the bytes | `webp-fragment-outside-data` (shim) |
| `CInt(stride)` overflow in `WebPIncrementalDecoder.init` | `webp-frame-width-overflows-c-int` (shim) |
| dynamic exclusivity (an owner in a class, re-entered from its closure) | `exclusivity-class-jxl-with-input`, `-jxl-process-input`, `-webp-decoded-rows` (the runtime aborts with SIGABRT) |

Not reachable from a client, with the reason:
- `JXLDecoder.processInput`'s `precondition(sink.row == nil)`: a second `processInput` on the same decoder needs the first's
  closure to call it, which is an exclusivity violation first (`misuse/exclusivity-jxl-process-input-reenter`, and the
  dynamic form `traps/exclusivity-class-jxl-process-input`).
- `Inflater.inflate`'s `UInt32` conversions: the counts are cut to `UInt32.max` first (`min`), so none can trap; reaching the cut
  needs a 4 GiB span. `ColorTransform.transform`'s pixel count is not cut: a span of 16 GiB or more (2^32 pixels) traps, by the
  layer's explicit `precondition`, which is the intended outcome.
- `AVIFDecoder`'s `UInt32(rowBytes)` and `width * 4 * height`: the sizes are libavif's 32-bit image dimensions of an image it
  decoded; no input reaches an overflow without a decoder that lies about its dimensions.
- JPEG XL rows outside the image: no longer a trap; `clean/jxl-rows-outside-the-image` checks the C++'s skip and clamp.
- WebP rows, width and stride that libwebp reports and the frame does not match: no longer a trap; `clean/webp-decoded-*-clipped`
  check the C++'s clip (`copyRows`, `copyWidth`) with the shim's modes `rows`, `rows-negative`, `width`, `narrow` and `stride`.
- A negative WebP frame size: not a trap; `WebPIncrementalDecoder.init` gives nil (CLAIMS.md, W7), which
  `clean/webp-frame-negative-size`, `-negative-width` and `-negative-height` check with the shim's modes `negative`, `negative-width` and `negative-height`, and
  `clean/webp-frame-zero-size` checks that a 0x0 frame (mode `zero`) still gets a decoder.
- `clean/color-transform-changes-bytes` runs a byte-changing transform (sRGB to a linear profile, `Support/LinearICC.swift`), since
  sRGB to sRGB is an identity that lcms2 optimises away and hides a write of the wrong bytes.

## What the catalogue does not hold

`nonisolated(unsafe) var shared = Inflater()` compiles under `-strict-memory-safety -Werror StrictMemorySafety`, so it has no
misuse entry: the language route is closed by the islands' rule (no `unsafe` spelling of any kind; UNSAFETY.md F5 in the islands' kit;
CLAIMS.md, "Language routes outside the layer"), not by the layer. So do `final class Box: @unchecked Sendable { var d = Inflater()! }`
and `extension Inflater: @retroactive @unchecked Sendable {}`: the compiler flags neither, and UNSAFETY.md F5
(`@unchecked Sendable` (except a U4 type), `nonisolated(unsafe)`) forbids both.

A KeyPath into an owner has no misuse entry either, because it does not fail with a diagnostic: it crashes the compiler.
With the toolchain main-snapshot-2026-11-01 (`-strict-memory-safety`, the layer's flags), in a client of the built module:

    import WebCoreImageCodecLibraries
    let path = \WebPIncrementalDecoder.width

makes `swift-frontend` abort (signal 6, in AST lowering) and writes no program. The program is rejected, but with no
diagnostic, so the catalogue (which expects a compile error with a message) cannot hold it. A later toolchain recheck of this
reproducer should turn it into a misuse entry (`misuse/keypath-into-owner.swift`, with the diagnostic it then gives); a KeyPath
to `WebPDemuxer.Frame.fragment` is a normal error (`fileprivate`), and is not the case.

## Negative controls (UNSAFETY.md, P, admission 5)

    check-controls.py --build <GTK build directory> [--results FILE] [--only SUBSTRING] [--jobs N] [--keep]

`controls/NAME.patch` removes ONE internal guarantee from a scratch copy of the layer's sources (the shipped sources carry no test
hook and are never touched), and `controls/NAME.swift` is the stress program that needs it. The tool compiles the layer fresh from the
unpatched sources and from the patched copy (`-Onone` and `-O`), builds the program against each, and requires: unpatched, exit 0;
patched, death by a signal on each of three runs. Where the layer's guarantee is itself a trap (a `precondition`), the program runs
the call in a child (`expectTrap`): the child's trap is the unpatched outcome (the program prints TRAPPED and exits 0), and any other
death of the child, a fault, ends the program by the same signal. Memory that must fault is placed in front of a `PROT_NONE` page
(`ctl_guard_end`), or is an array of 8 MiB that malloc maps and free unmaps. Fixtures come from the libraries' own encoders.

| Control | Guarantee removed | Claim | Patched outcome |
|---|---|---|---|
| `zlib-output-clamp` | `avail_out` clamped to the output span | O3, Z1 | SIGSEGV in zlib |
| `zlib-input-clamp` | `avail_in` clamped to the input span | O3, Z1 | SIGSEGV in zlib |
| `zlib-stream-freed-before-end` | `inflateEnd` before the `z_stream` is freed | O2, Z2 | SIGSEGV in `inflateEnd` |
| `zlib-stream-moves` | the `z_stream` pinned on the heap | Z2 | exit 0: zlib answers `Z_STREAM_ERROR` (its state's back-pointer check) |
| `zlib-pointers-kept` | `next_in`/`next_out` cleared after the call | Z1 | exit 0: nothing reads them outside `inflate` |
| `avif-io-memory-held` | the decoder holds the bytes given to the IO | V1, A1 | SIGSEGV in libdav1d reading them |
| `avif-reparse-reset`, `avif-reparse-order` | a fresh handle before the bytes are replaced; the old handle destroyed before the old bytes are freed | V1 | exit 0: libavif's `avifDecoderParse` rebuilds its state and `avifDecoderDestroy` reads no input bytes |
| `avif-convert-size` | `rowBytes * height` checked against the pixels | V2, O3 | SIGSEGV writing past the span |
| `color-count` | the pixel count is `byteCount / 4` | O3, L2 | SIGSEGV in lcms2 |
| `color-whole-pixels` | the whole-pixel precondition | O3 | exit 0: the count rounds down, in bounds |
| `webp-incremental-input-held` | the incremental decoder holds its frame's bytes | W4, A1 | SIGSEGV in `WebPIUpdate` |
| `webp-demuxer-input-held` | the demuxer's own hold of the bytes it demuxed (frames keep a share of their own) | W1, A1 | exit 0: the demuxer answers from what it parsed, and a decode of the frame reads the frame's share |
| `webp-frame-data-held` | the frame keeps a share of the bytes its fragment lies in | W1, W4, A1 | SIGSEGV in `WebPIUpdate` reading the freed input |
| `webp-rows-count` | the row count cut to the frame's height (`-O` only: in Debug the standard library's range check traps first) | W5, O3 | SIGSEGV reading the rows |
| `avif-has-image-gate` | the `hasImage` gate of `convertToBGRA8`, in two states (parsed with nothing decoded; first decode of a cut file failed) | V3 | exit 0: libavif's image is allocated and empty there; not the state the gate is for |
| `avif-has-image-gate-stale-planes` | the same gate, after a decode of image 1 and a failed seek back to image 0 of a sequence (`ctl_avif_sequence`, libavif's encoder) | V3 | SIGSEGV in `convertToBGRA8` reading the codec's freed planes |
| `jxl-input-released` | `JxlDecoderReleaseInput` before `withInput` returns | J1, A1 | SIGSEGV in libjxl reading the freed input |
| `jxl-callback-context` | the callback's context is the decoder's own `RowSink` | A3 | SIGSEGV in `RowSink.deliver` |
| `jxl-row-closure-cleared` | the row closure cleared when `processInput` returns | A2 | SIGILL (`withoutActuallyEscaping`) |
| `jxl-row-cut` | a row cut at the right edge | J2 | SIGSEGV reading the row |
| `jxl-row-drop` | a row starting outside the image dropped | J2 | SIGSEGV reading the row |

`webp-rows-count` and `jxl-*` with the shims use `traps/shims/*.c` (modes `rows-huge`, `guard-cut`, `guard-drop`).
