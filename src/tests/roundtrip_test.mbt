///|
/// Black-box Brotli roundtrip across quality levels.
test "brotli roundtrip (default quality)" {
  let data : FixedArray[Byte] = FixedArray::make(200, b'\x00')
  for i in 0..<200 {
    data[i] = (i % 50).to_byte()
  }
  let compressed = @fbr.brotli_sync(data)
  let decompressed = @fbr.unbrotli_sync(compressed)
  assert_eq(decompressed.length(), data.length())
  for i in 0..<data.length() {
    assert_eq(decompressed[i], data[i])
  }
}

///|
test "brotli roundtrip (multiple qualities)" {
  let data : FixedArray[Byte] = FixedArray::make(512, b'\x00')
  for i in 0..<512 {
    data[i] = ((i * 7 + 3) % 64).to_byte()
  }
  for q in [0, 1, 2, 5, 9, 10, 11] {
    let compressed = @fbr.brotli_sync(data, opts={
      ..@fbr.BrotliOptions::default(),
      quality: q,
    })
    let decompressed = @fbr.unbrotli_sync(compressed)
    assert_eq(decompressed.length(), data.length())
    for i in 0..<data.length() {
      assert_eq(decompressed[i], data[i])
    }
  }
}

///|
test "brotli roundtrip (empty input)" {
  let data : FixedArray[Byte] = FixedArray::make(0, b'\x00')
  let compressed = @fbr.brotli_sync(data)
  let decompressed = @fbr.unbrotli_sync(compressed)
  assert_eq(decompressed.length(), 0)
}

///|
/// Literal-heavy roundtrip that drives the decoder's single-literal-tree fast
/// path (and its single-block-type sub-path) over long insert runs. The data is
/// a skewed byte distribution with few long repeats, so the encoder keeps most
/// of it as literals rather than copies. Covering several qualities and sizes
/// exercises both the tight no-block-tracking inner loop and the general path.
test "brotli roundtrip (literal-heavy, single literal tree path)" {
  for size in [1024, 8192, 33000] {
    let data : FixedArray[Byte] = FixedArray::make(size, b'\x00')
    let mut state = 0x1234_5678
    for i in 0..<size {
      // xorshift-ish pseudo-random stream squeezed into a small alphabet so
      // matches are rare and literals dominate.
      state = state * 1103515245 + 12345
      data[i] = (((state >> 16) & 0x3f) + 0x20).to_byte()
    }
    for q in [2, 4, 6, 9, 11] {
      let compressed = @fbr.brotli_sync(data, opts={
        ..@fbr.BrotliOptions::default(),
        quality: q,
      })
      let decompressed = @fbr.unbrotli_sync(compressed)
      assert_eq(decompressed.length(), data.length())
      for i in 0..<data.length() {
        assert_eq(decompressed[i], data[i])
      }
    }
  }
}

///|
/// Match-heavy roundtrip that exercises the encoder's lazy-match lookahead and
/// its carry-forward deferral (a longer match one byte ahead defers the current
/// position). Overlapping near-repeats with small shifts make deferrals common,
/// so this guards the carry-forward path's correctness across qualities.
test "brotli roundtrip (lazy-match deferral path)" {
  for size in [4096, 20000] {
    let data : FixedArray[Byte] = FixedArray::make(size, b'\x00')
    for i in 0..<size {
      // Interleave two periodic patterns of nearby periods so the longest
      // available match length shifts by one between adjacent positions.
      let a = (i % 61).to_byte()
      let b = (i % 64).to_byte()
      data[i] = if i % 3 == 0 { a } else { b }
    }
    for q in [2, 3, 5, 7, 9, 11] {
      let compressed = @fbr.brotli_sync(data, opts={
        ..@fbr.BrotliOptions::default(),
        quality: q,
      })
      let decompressed = @fbr.unbrotli_sync(compressed)
      assert_eq(decompressed.length(), data.length())
      for i in 0..<data.length() {
        assert_eq(decompressed[i], data[i])
      }
    }
  }
}

///|
test "brotli_bytes and unbrotli_bytes roundtrip Bytes and sub-slices" {
  let payload : Bytes = b"Hello, MoonBit Brotli! Hello, MoonBit Brotli! 0123456789"
  let compressed = @fbr.brotli_bytes(payload)
  let decompressed = @fbr.unbrotli_bytes(compressed)
  assert_eq(decompressed, payload)

  // Empty BytesView roundtrip
  let empty_compressed = @fbr.brotli_bytes(b"")
  assert_eq(@fbr.unbrotli_bytes(empty_compressed), b"")

  // Sub-slice view (non-zero start offset and shortened end)
  let slice : BytesView = payload[7:22]
  let slice_compressed = @fbr.brotli_bytes(slice, opts={
    ..@fbr.BrotliOptions::default(),
    quality: 5,
  })
  assert_eq(@fbr.unbrotli_bytes(slice_compressed), slice.to_owned())

  // Guard max_input_size before allocation in both Bytes helpers
  let tiny_enc_opts : @fbr.BrotliOptions = {
    ..@fbr.BrotliOptions::default(),
    max_input_size: 4,
  }
  try @fbr.brotli_bytes(payload, opts=tiny_enc_opts) catch {
    err =>
      assert_eq(
        err,
        @fbr.fbr_err(InvalidZipData, msg="input exceeds max_input_size"),
      )
  } noraise {
    _ => fail("expected InvalidZipData for oversized brotli_bytes input")
  }

  let tiny_dec_opts : @fbr.UnbrotliOptions = {
    ..@fbr.UnbrotliOptions::default(),
    max_input_size: 1,
  }
  try @fbr.unbrotli_bytes(compressed, opts=tiny_dec_opts) catch {
    err =>
      assert_eq(
        err,
        @fbr.fbr_err(InvalidZipData, msg="input exceeds max_input_size"),
      )
  } noraise {
    _ => fail("expected InvalidZipData for oversized unbrotli_bytes input")
  }
}

///|
test "public Options Eq and root error helpers" {
  let d1 = @fbr.UnbrotliOptions::default()
  let d2 = @fbr.UnbrotliOptions::default()
  let d3 = { ..d1, max_output_size: 1024, }
  assert_eq(d1, d2)
  assert_true(d1 != d3)

  let e1 = @fbr.BrotliOptions::default()
  let e2 = @fbr.BrotliOptions::default()
  let e3 = { ..e1, quality: 4, }
  assert_eq(e1, e2)
  assert_true(e1 != e3)

  let err = @fbr.fbr_err(BrotliInvalidPadding, msg="bad tail")
  assert_eq(@fbr.fbr_error_code_to_int(BrotliInvalidPadding), 12)
  inspect(err, content="FbrError(BrotliInvalidPadding: bad tail)")
}
