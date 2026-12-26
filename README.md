# fbr - Brotli for MoonBit

`fbr` is a pure MoonBit Brotli (`.br`) encoder and decoder.

The package is split so applications can choose the smallest dependency graph
for their use case:

- Decode only: import `hustcer/fbr/decode`
- Encode only: import `hustcer/fbr/encode`
- Full convenience API: import `hustcer/fbr`

## Small Artifacts By Design

`fbr` keeps decode, encode, and the root facade in separate packages. A
decode-only application can import `hustcer/fbr/decode` without making encoder
code reachable, and an encode-only application can import `hustcer/fbr/encode`
without making decoder code reachable. The root `hustcer/fbr` package remains a
convenience facade for applications that want both sides.

The Brotli static dictionary is also stored in a wasm-friendly form. The RFC
dictionary is 122,784 bytes; representing it as one huge `FixedArray[Byte]`
literal can make wasm-gc emit one initialization instruction per byte. `fbr`
stores the bytes as immutable `Bytes` chunks in `src/internal/brotli/` and
assembles them into an immutable `Bytes` table, so the dictionary stays in data
segments instead of a large block of generated startup code. This keeps
decode-only wasm-gc artifacts close to the real data size without changing the
public API, the dictionary bytes, or the codec behavior.

Recent `just size js,wasm-gc,native` output:

| target  | case        |     size |
| ------- | ----------- | -------: |
| wasm-gc | decode-only | 157.4 kB |
| wasm-gc | encode-only | 196.0 kB |
| wasm-gc | full        | 217.7 kB |
| js      | decode-only | 629.1 kB |
| js      | encode-only | 913.0 kB |
| js      | full        |   1.0 MB |
| native  | decode-only | 462.0 kB |
| native  | encode-only | 567.0 kB |
| native  | full        | 605.4 kB |

## Installation

```bash
moon add hustcer/fbr
```

Or add `hustcer/fbr` to your `moon.mod` dependencies:

```moonbit
deps = { "hustcer/fbr": "0.9.0" }
```

## Decode Only

```moonbit
let plain = @decode.unbrotli_sync(compressed)
// Or work directly with immutable Bytes / BytesView:
let plain_bytes = @decode.unbrotli_bytes(compressed_bytes)
```

Use `hustcer/fbr/decode` in `moon.pkg`:

```moonbit
import {
  "hustcer/fbr/decode"
}
```

## Encode Only

```moonbit
let compressed = @encode.brotli_sync(
  data,
  opts={
    ..@encode.BrotliOptions::default(),
    quality: 9,
    window_bits: 22,
  },
)
// Or work directly with immutable Bytes / BytesView:
let compressed_bytes = @encode.brotli_bytes(b"hello brotli")
```

Use `hustcer/fbr/encode` in `moon.pkg`:

```moonbit
import {
  "hustcer/fbr/encode"
}
```

## Full API

The root package exposes facade wrappers and type aliases for convenience:

```moonbit
let compressed = @fbr.brotli_sync(data)
let plain = @fbr.unbrotli_sync(compressed)
let compressed_bytes = @fbr.brotli_bytes(b"hello brotli")
let plain_bytes = @fbr.unbrotli_bytes(compressed_bytes)
```

Use `hustcer/fbr` in `moon.pkg`:

```moonbit
import {
  "hustcer/fbr"
}
```

Size-sensitive applications should import `hustcer/fbr/decode` or
`hustcer/fbr/encode` directly instead of the root facade.

## Streams

`UnbrotliStream` is a true incremental sliding-window decompressor. It maintains
a resumable state machine and a bounded ring buffer up to `1 << window_bits`
bytes (grown lazily from `min(4096, 1 << window_bits)`), emitting decoded output
through `ondata` as data becomes available (including mid-metablock):

- **Window-bounded memory.** Peak window memory is capped at `1 << window_bits`
  bytes regardless of total output length.
- **Linear incremental decoding.** Commands, literals, backward copies, and
  uncompressed/metadata blocks resume across arbitrary chunk boundaries
  (including 1-byte pushes) without re-decoding completed work.
- **`UnbrotliOptions.out` is ignored.** Streaming output is delivered only
  through `ondata`; unlike one-shot `unbrotli_sync`, the stream does not write
  into a caller-provided buffer.

`BrotliStream` is a buffering convenience wrapper. It stores input chunks until
`push(chunk, final_=true)`, then calls `brotli_sync` and emits the result.

```moonbit
let stream = @encode.BrotliStream::new()
stream.set_ondata((chunk, is_final) => {
  // handle compressed chunk
})
stream.push(chunk1)
stream.push(chunk2, final_=true)
```

## Status

- `brotli_sync` and `brotli_bytes` support quality levels `0..=11`.
- `unbrotli_sync`, `unbrotli_bytes`, and `UnbrotliStream` decode RFC 7932 Brotli
  streams, including static dictionary references and transforms.
- `BrotliOptions` exposes `quality`, `window_bits`, and `max_input_size`, and
  derives `Eq` and `Debug`.
- `UnbrotliOptions` exposes an optional caller-provided output buffer (used by
  `unbrotli_sync`; ignored by `UnbrotliStream`), `max_output_size`, and
  `max_input_size`, and derives `Eq` and `Debug`.
- `FbrError` and `FbrErrorCode` implement `Eq`, `Debug`, and `Show`.
- `common` exposes only the shared public error, stream callback, and default
  limit types; internal RFC 7932 tables and helpers live in the module-private
  `src/internal/brotli/` package using immutable `Bytes` and `ReadOnlyArray`
  tables.
- In production builds, `decode` and `encode` never import each other (`encode`'s
  `moon.pkg` imports `decode` only for white-box tests).
- The root package imports `common`, `decode`, and `encode`, and contains only
  facade wrappers, type aliases, and shared error/default aliases.
- `BrotliStream` is a buffering convenience wrapper, not a true incremental
  Brotli encoder.
- `tools/` includes fixture, conformance, fuzz, size, and benchmark scripts.
- All quality levels `0..=11` emit standard compressed Brotli streams (with
  stored fallback when input is incompressible); q10 and q11 are valid but may
  still be larger than Google Brotli's full Zopfli output — see the release
  report for measured data.

## Size Verification

Run the JS artifact split check before release:

```bash
just size
```

To inspect both JS and wasm-gc artifact sizes:

```bash
just size js,wasm-gc
```

The check builds three temporary release applications:

- decode-only, importing `hustcer/fbr/decode`
- encode-only, importing `hustcer/fbr/encode`
- full, importing `hustcer/fbr`

For the JS target it scans the linked artifact and fails if the decode-only
artifact contains encode package markers, or the encode-only artifact contains
decode package markers.

For wasm-gc, the same command reports the linked artifact sizes for the three
import shapes. This is useful for catching large static-data representation
regressions during review: the Brotli dictionary should be carried as
bytes/data plus a small number of chunk copies, not as tens of thousands of
`array.set` initialization instructions.

See [docs/brotli-pkg.md](https://github.com/hustcer/fbr/blob/main/docs/brotli-pkg.md) for the package split rationale
and [docs/brotli_release_report.md](https://github.com/hustcer/fbr/blob/main/docs/brotli_release_report.md) for recorded Brotli
benchmark data.
