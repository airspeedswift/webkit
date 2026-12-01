# WebCoreImageCodecLibraries: what its `unsafe` relies on

This module owns the handles of zlib, libwebp, libavif, libjxl and lcms2 for WebCore's image decoders, and gives
them an interface that Swift written without `unsafe`, under `-strict-memory-safety`, cannot use to violate memory.
Its `unsafe` expressions rely on the claims below and on nothing else. Each source comment that cites a claim names
it by its label. A change to the layer that adds an `unsafe` expression resting on something not listed here adds
the claim first.

## The layer's own invariants

- **O1. One handle, one owner.** Each owner (`Inflater`, `WebPDemuxer`, `WebPIncrementalDecoder`, `AVIFDecoder`,
  `JXLDecoder`, `ColorProfile`, `ColorTransform`) is `~Copyable`, gets its handle from one create call in its own
  initializer (`AVIFDecoder.makeDecoder`, used by `init` and `parse`; `ColorProfile.init(adopting:)`, private and
  `@unsafe`, used by its two factories), stores it `private`, never returns it, and destroys it once in `deinit`.
  Holds because the handle is never named outside its type, and `~Copyable` runs `deinit` exactly once.
- **O2. Destroy before free.** Each `deinit` destroys the handle before the stored inputs and buffers it reads are
  released: the `deinit` body runs before stored properties are destroyed, and the buffers the layer allocates are
  freed after the handle's destroy call in the same body.
- **O3. Sizes before pointers.** Every pointer the layer forms from a caller's `Span` or `MutableSpan` is given to
  the library with a count no larger than the span's (`inflate`'s `avail_in`/`avail_out`, `convertToBGRA8`'s
  `rowBytes * height`, `transform`'s pixel count), checked by a `precondition` or by construction (`min`) before the
  pointer is formed, and conversions to the C widths trap on overflow. `transform`'s pixel count is `byteCount / 4`,
  and its own `precondition` traps for 2^32 pixels or more (a span of 16 GiB or more), before the conversion.
- **O4. Only element types with no invalid bit pattern.** A span a library writes raw bytes over is a `MutableSpan`
  of `UInt8` or `UInt32` and of no other type: `AVIFDecoder.convertToBGRA8` and `ColorTransform.transform` have one
  concrete overload for each, and the generic helper behind them is `private` and constrained to
  `FixedWidthInteger & UnsignedInteger & BitwiseCopyable` (the last only to reach `withUnsafeMutableBytes`;
  the two overloads are its only callers). There is no generic parameter over `BitwiseCopyable` (which `Bool`,
  `Optional`, enums and `StaticString` conform to) and no marker protocol a client could adopt. `Inflater.inflate`
  takes `UInt8` spans, `JXLDecoder`'s rows and `WebPIncrementalDecoder`'s rows are read-only `Span<UInt8>`, and
  `ColorProfile(iccData:)` reads a `Span<UInt8>`: no other public API in the five files is generic over an element
  type that the layer writes or reads as raw bytes (`withInput` and `withDecodedRows` are generic only over the
  closure's result). `misuse/element-*` shows that spans of `StaticString`, `Bool`, `UInt16?`, an enum, `UInt16` and
  `Int32` do not compile, for both calls, and the safety review's reproducer.

## Swift

- **A1. A held array keeps its address.** A native `[UInt8]` (always native on Linux and Windows: no bridging) that
  an owner stores and never mutates has one element address for as long as the owner lives: the owner's reference
  keeps the storage alive, and any other holder's mutation copies it first, since the storage is not uniquely
  referenced. So a pointer from `withUnsafeBufferPointer` on it stays valid after the closure, until the owner is
  destroyed or replaces the array (only `AVIFDecoder.parse`, after destroying any handle that was given the old
  array).
- **A2. The row closure.** `withoutActuallyEscaping` traps if the closure is still referenced when its body
  returns; `RowSink.row` is cleared by `defer` before then, so the closure is never called after `processInput`.
- **A3. The callback's context.** `RowSink` is a class instance the `JXLDecoder` holds in a `let` for its whole
  life; `Unmanaged.passUnretained` of it is valid while the decoder lives, which outlasts every call the library
  can make into the callback (J2, O2).

## zlib

- **Z1.** `inflate` reads `next_in` and writes `next_out` only during the call, and only `avail_in` and
  `avail_out` bytes. The layer sets them for one call and clears them before returning.
- **Z2.** `inflateInit2_` stores a pointer to the `z_stream` in its state and checks it on each call, so the
  stream must not move: it is a heap allocation, freed in `deinit` after `inflateEnd`.

## libwebp

- **W1.** `WebPDemux` and `WebPDemuxPartial` copy the `WebPData` struct and keep its `bytes` pointer, reading it
  until `WebPDemuxDelete`: the demuxer parses in place and its iterators point into the bytes (demux.h: "'dmux'
  must persist for the lifetime of 'iter'"). `WebPDemuxer` holds the array (A1), and each `Frame` it makes holds a share of it
  (the load-bearing one: the decoder made from the frame reads it, W4).
- **W2.** `WebPDemuxGetFrame`'s `fragment` points into those bytes. The layer converts it to a range of the held
  array and traps if it is not inside.
- **W3.** `WebPINewDecoder` keeps the `WebPDecBuffer` pointer, and with `is_external_memory` writes at most
  `u.RGBA.size` bytes at `u.RGBA.rgba` with `u.RGBA.stride` between rows, until `WebPIDelete`. Both are heap
  allocations of the decoder, freed after `WebPIDelete`.
- **W4.** `WebPIUpdate` reads the data in place (decode.h: "data buffer is not copied to the internal memory"),
  until the next update or the decoder's deletion. `WebPIncrementalDecoder` holds a share of the frame's array (A1).
- **W5.** `WebPIDecGetRGB` reports `last_y` rows decoded and the decoded width. The layer does not trust either, nor
  the stride: it cuts the row count to `0...height` and the width to the frame's, as `WEBPImageDecoder::applyPostProcessing`
  does (`copyRows`, `copyWidth`, and a count of no rows returns), and uses its own stride, so a width or stride that
  disagrees with the frame's gives clipped rows, never a trap (the C++ has none: R11). The span is formed from the
  cut count and the layer's own stride only. The destination buffer is zeroed when it is allocated (one allocation, one
  fill), so the bytes of a row past what libwebp wrote (a decoded width under the frame's) are zero, never uninitialised.
- **W6.** `WebPDemuxPartial`'s state out-parameter is one of `WebPDemuxState`'s four values (demux.h). The layer
  does not rely on it: `WebPDemuxer.State.init` maps every value but the three it names, one the enum does not name
  included, to `parseError`, the state the C++'s only test (`!= WEBP_DEMUX_DONE`) treats as "not complete".
- **W7.** `WebPDemuxGetFrame` reports the frame's width and height, which size the decoder's buffer and stride (W3).
  The layer does not rely on them being non-negative: `WebPIncrementalDecoder.init` checks both at entry and gives nil
  for a negative one (a negative width and height would make a positive size with a negative stride, which libwebp
  writes backwards from). Zero is accepted: the demuxer reports a partial frame as 0x0 until its header arrives.

## libavif

- **V1.** `avifDecoderSetIOMemory` keeps the pointer and reads through it (and keeps pointers into it, as a
  persistent memory IO) until the IO is replaced or the decoder destroyed. The layer never replaces the IO on a
  live handle: the first `parse` uses the handle `init` made (which has no IO and takes the first
  bytes), and every later `parse` destroys the old handle before it replaces the held array.
- **V2.** `avifImageYUVToRGB` writes `rowBytes` bytes a row for the image's `height` rows at `pixels`, and no more.
  The layer sets `rowBytes = width * 4` from the image's own width and checks `rowBytes * height` against the span,
  whose elements are `UInt8` or `UInt32` (O4).
- **V3.** After `avifDecoderNextImage` or `avifDecoderNthImage` returns `AVIF_RESULT_OK`, `decoder->image` points
  to the decoded image until the next call that decodes or parses. The layer reads it only then (`hasImage`).

## libjxl

- **J1.** `JxlDecoderSetInput`'s bytes "may be used by the decoder until JxlDecoderReleaseInput is called or the
  decoder is destroyed or reset" (decode.h), and no longer. `withInput` releases before returning and the input `Span` outlives the call.
- **J2.** The image-out callback is called only from within `JxlDecoderProcessInput`, on the calling thread when no
  parallel runner is set (the layer sets none), with `opaque` as registered, `num_pixels` pixels of the registered
  format at `pixels`, at `(x, y)` inside the image. The layer drops a row that starts outside the basic info's size and cuts one at the right edge,
  as `JPEGXLImageDecoder::imageOut` does; it never traps on one.
- **J3.** `JxlDecoderSetImageOutCallback` copies the `JxlPixelFormat`; the pointer to the local needs to outlive
  the call only.
- **J4.** `JxlDecoderGetColorAsICCProfile` writes at most `size` bytes (the bounded `MutableSpan` overload, the
  module's API notes, C2).

## lcms2

- **L1.** `cmsCreateTransform` computes its pipeline from the profiles and keeps no reference to them: a profile
  may be closed while the transform lives (as the C++ closed its sRGB profile at once).
- **L2.** `cmsDoTransform` in place over `n` pixels of a 4-byte format reads and writes `4n` bytes at the pointer,
  whatever the bytes are, so the span's elements must be ones that every bit pattern is valid for (O4).
- **L3.** `TYPE_BGRA_8` and `TYPE_RGBA_8` are the values `PixelFormat.lcmsValue` computes from lcms2.h's macros
  (lcms2 2.16, lines 695-803).
- **L4.** `cmsOpenProfileFromMem` copies the bytes it is given (the bounded `RawSpan` overload, C2).

## Closed imported enums

The module maps (`EnumExtensibility: closed`, C2) make `avifResult`, `JxlDecoderStatus`, `VP8StatusCode` and
`WebPDemuxState` exhaustive Swift enums. No `switch` over one relies on that: `JXLDecoder.Status.init` and
`WebPIncrementalDecoder.update` have a `default`, `WebPDemuxer.State.init` has one (W6), and the `avifResult` uses
are comparisons with `.AVIF_RESULT_OK`. What remains is that Swift reads a value the library never writes outside
the enum's cases as one of them or as undefined; each of the four is written by the library from its own list.

## Language routes outside the layer

- **`nonisolated(unsafe)`.** `nonisolated(unsafe) var shared = Inflater()` compiles under `-strict-memory-safety
  -Werror StrictMemorySafety` with the toolchain the layer is built with: the compiler does not flag it, so there is no
  misuse entry (the catalogue holds only what fails to compile). The owners' thread confinement (they are not
  `Sendable`; `sending` gives up the sender's access) therefore rests, for this one spelling, on the islands' rule
  (UNSAFETY.md, F0 and F5, and the island grants): no `unsafe` spelling of any kind, `nonisolated(unsafe)` included,
  which `unsafety-check.py` rejects. It is the language's route, not the layer's.
- **`@unchecked Sendable`, including retroactive on an owner.** `final class Box: @unchecked Sendable { var d = Inflater()! }`
  and `extension Inflater: @retroactive @unchecked Sendable {}` also compile under `-strict-memory-safety -Werror
  StrictMemorySafety`, with no diagnostic: the compiler does not flag them, so there is no misuse entry. (`@retroactive
  Sendable` without `@unchecked`, on an owner or on `Frame`, is a compile error, so is `unowned` or `weak` of an owner, and
  `unowned(unsafe)` is flagged.) The island's rule closes them, in the same entry as `nonisolated(unsafe)`: UNSAFETY.md, F5
  ("`@unchecked Sendable` (except a U4 type), `nonisolated(unsafe)`", instead "real isolation, or U4"), which `unsafety-check.py`
  rejects. The layer defines none (its only `Sendable` type is `Events`). It is the language's route, not the layer's.

## Which guarantees keep memory safe, and which are defence in depth

The negative controls (`Tests/controls/`) remove one guarantee each. Those whose removal crashes are load-bearing.
The rest are listed here with what they are, and so are the load-bearing ones that a no-crash control was once thought to cover:

| Guarantee | Load-bearing for memory safety? |
|---|---|
| `z_stream` pinned on the heap (`zlib-stream-moves`, Z2) | No: zlib's own back-pointer check turns a move into `Z_STREAM_ERROR`, and it never writes through the stale address. Defence in depth, and what makes `inflateEnd` valid. |
| `next_in/out`, `avail_in/out` cleared after each call (`zlib-pointers-kept`, Z1) | No: the layer sets all four before every call and zlib reads them only inside `inflate`. Defence in depth. |
| Fresh handle before the bytes are replaced (`avif-reparse-reset`, V1) | No with libavif 1.x: `avifDecoderParse` rebuilds its state from the new IO. Defence in depth, kept for the persistent-IO claim. |
| Old handle destroyed before the old bytes are freed (`avif-reparse-order`, V1) | No with libavif 1.x: `avifDecoderDestroy` reads no input bytes. Defence in depth, same reason. |
| Span is whole 4-byte pixels (`color-whole-pixels`, O3) | No: the count is `byteCount / 4` rounded down, in bounds. An API contract; the division is what keeps memory safe. |
| The demuxer's own hold of the array it demuxed (`webp-demuxer-input-held`, W1) | No: with only the demuxer's pointer left dangling (the frames keep a share of their own), a freed 8 MiB input, `frameCount`, `canvasWidth`, `frame(at:)` and a full `WebPIncrementalDecoder` decode of the frame all run to the end: libwebp answers from what it parsed (its `GetFrame` forms `mem_buf + offset` and reads nothing). The fragment check (W2) stays, made against the frames' own copy (`share.count`), so the control removes only the demuxer's hold. Defence in depth. |
| `Frame` keeps a share of the array its fragment lies in (`webp-frame-data-held`, W1, W4) | **Yes.** Without it (`Frame` holds the address only) the decoder made from the frame reads the freed 8 MiB input in `WebPIUpdate`: SIGSEGV. This is the guarantee the first form of `webp-demuxer-input-held` also removed (its patch emptied `Frame.data`), but its stress never decoded the frame, so it could not show it. |
| Width and stride compared with the configured ones (`webp-width-stride`, W5) | No, and the check is gone: the layer uses its own width cut and stride, so there is nothing left to remove. |
| `hasImage` gating of the image read (V3) | **Yes** (`avif-has-image-gate-stale-planes`): see below. |

`hasImage` (V3) is load-bearing. `avifDecoderCreate` allocates `decoder->image`, so the pointer is never null, and in the
two states `avif-has-image-gate` tries (a parse with nothing decoded; the first decode of a truncated file failing) the
image is empty and allocated, so the gate's removal reads nothing dangling there (that control exits 0 and stays as that
record). The state the gate is for is a third: libavif's non-grid path lends `decoder->image` the codec's planes
(`imageOwnsYUVPlanes` is false), and a later `avifDecoderNthImage` that seeks back flushes, which destroys the codec,
without clearing the image's planes; when that later decode fails the planes dangle, and `convertToBGRA8` without the
gate reads them. `avif-has-image-gate-stale-planes` makes this happen: a three-image AVIF sequence from libavif's own
encoder (images 0 and 1 keyframes, so the sample table lists sync samples), the first image's data corrupt; image 1
decodes, `nthImage(0)` fails, and `convertToBGRA8` into a guard-page buffer. With the gate removed it dies by SIGSEGV
(patched, `-Onone` and `-O`, three runs each); with the gate it returns false. The run sets a fixed malloc mmap
threshold, so the freed planes are unmapped rather than kept by malloc's heap. Without the gate the failed decode leaves a
dangling `decoder->image` that the layer would read; with it every failing decode, parse and `nthImage` path clears
`hasImage` (reviewed).

## What would replace the unsafe parts

An import of a C handle with create and destroy calls as a `~Copyable` owner, and a lifetime annotation saying that
a handle keeps an input until a named call releases it (WebP's demuxer and incremental decoder, AVIF's IO, JPEG XL's
input). Bounds on the struct fields and callback parameters that carry library buffers (`WebPIterator.fragment`,
`JxlImageOutCallback`'s `pixels`) would let Swift form those spans without a claim.
