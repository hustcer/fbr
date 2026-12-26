///|
test "short matches respect the requested window at every quality" {
  let data = FixedArray::make(9600, b'\x00')
  let mut state : UInt32 = 1
  for i in 0..<4800 {
    state = state * 1664525 + 1013904223
    data[i] = (state >> 24).reinterpret_as_int().to_byte()
    data[i + 4800] = if i % 8 == 7 {
      (data[i].to_int() ^ 1).to_byte()
    } else {
      data[i]
    }
  }
  for window_bits in [13, 12, 10] {
    for quality in 0..<=11 {
      let compressed = @fbr.brotli_sync(data, opts={
        ..@fbr.BrotliOptions::default(),
        quality,
        window_bits,
      })
      let decoded = @fbr.unbrotli_sync(compressed)
      assert_eq(decoded.length(), data.length())
      for i in 0..<data.length() {
        assert_eq(decoded[i], data[i])
      }
    }
  }
}

///|
test "q3 and q4 short matches do not discard a compressible block at the command limit" {
  // Each unique record offers a 6..9-byte copy, followed by a long zero tail.
  // The former 52,000-command cap (q3) and 100,000-per-MiB cap (q4) discarded
  // the parse on large blocks with 200,000+ short copies.
  for case in [(60000, 700000), (200000, 2200000)] {
    let (records, size) = case
    let data = FixedArray::make(size, b'\x00')
    for i in 0..<records {
      for j in 0..<6 {
        data[i * 10 + j] = (201 + j).to_byte()
      }
      for j in 0..<4 {
        data[i * 10 + 6 + j] = ((i >> (24 - j * 8)) & 255).to_byte()
      }
    }
    for quality in [3, 4] {
      let compressed = @fbr.brotli_sync(data, opts={
        ..@fbr.BrotliOptions::default(),
        quality,
      })
      let decoded = @fbr.unbrotli_sync(compressed)
      assert_eq(decoded.length(), data.length())
      for i in 0..<data.length() {
        assert_eq(decoded[i], data[i])
      }
      // The previous min=10 profile emitted 327,561 bytes on the 700 KB case.
      assert_true(compressed.length() < size * 4 / 7)
    }
  }
}

///|
test "encoder handles blocks with >= 301 distinct command symbols end to end" {
  // Vary insert_length (0..24) x copy_length (4..24) across one block so the
  // command Huffman tree receives well over 300 distinct command symbols.
  let buf : Array[Byte] = []
  let mut seed : UInt32 = 17
  let next_byte = fn() {
    seed = seed * 1664525U + 1013904223U
    (seed >> 24).reinterpret_as_int().to_byte()
  }
  // Emit a base pattern bank we can copy arbitrary lengths (4..=48) from.
  let bank_len = 128
  for i in 0..<bank_len {
    buf.push(((i * 37 + 13) & 0xff).to_byte())
  }
  let insert_lens : Array[Int32] = [
    0, 1, 2, 3, 4, 5, 6, 7, 9, 12, 16, 20, 26, 36, 52, 76, 110, 160,
  ]
  let copy_lens : Array[Int32] = [
    4, 5, 6, 7, 8, 9, 10, 12, 15, 19, 24, 31, 40, 52, 70, 96, 120,
  ]
  for il in insert_lens {
    for cl in copy_lens {
      for _ in 0..<il {
        buf.push(next_byte())
      }
      for j in 0..<cl {
        buf.push(buf[j])
      }
    }
  }
  let data = FixedArray::make(buf.length(), b'\x00')
  for i in 0..<buf.length() {
    data[i] = buf[i]
  }
  for quality in [2, 4, 9] {
    let compressed = @fbr.brotli_sync(data, opts={
      ..@fbr.BrotliOptions::default(),
      quality,
    })
    let decoded = @fbr.unbrotli_sync(compressed)
    assert_eq(decoded.length(), data.length())
    for i in 0..<data.length() {
      assert_eq(decoded[i], data[i])
    }
  }
}
