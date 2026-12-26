///|
fn test_slice(
  data : FixedArray[Byte],
  start : Int32,
  end : Int32,
) -> FixedArray[Byte] {
  let out = FixedArray::make(end - start, b'\x00')
  if out.length() > 0 {
    data.blit_to(out, len=out.length(), src_offset=start, dst_offset=0)
  }
  out
}

///|
test "BrotliStream - basic usage" {
  let stream = @fbr.BrotliStream::new()
  let output : Array[FixedArray[Byte]] = []
  stream.set_ondata((data, _) => output.push(data))
  let data : FixedArray[Byte] = [1, 2, 3]
  stream.push(data, final_=true)
  assert_true(output.length() > 0)
  let decoded = @fbr.unbrotli_sync(output[0])
  assert_eq(decoded.length(), data.length())
  assert_eq(decoded[0], data[0])
  assert_eq(decoded[1], data[1])
  assert_eq(decoded[2], data[2])
}

///|
test "UnbrotliStream - basic usage" {
  let data : FixedArray[Byte] = [1, 2, 3, 4, 5]
  let compressed = @fbr.brotli_sync(data)
  let stream = @fbr.UnbrotliStream::new()
  let output : Array[FixedArray[Byte]] = []
  stream.set_ondata((data, _) => output.push(data))
  stream.push(compressed, final_=true)
  assert_true(output.length() > 0)
  let result = output[0]
  assert_eq(result.length(), 5)
}

///|
test "UnbrotliStream emits complete meta-block before final input" {
  let data : FixedArray[Byte] = FixedArray::make(128, b'\x00')
  for i in 0..<data.length() {
    data[i] = (i & 0xff).to_byte()
  }
  let compressed = @fbr.brotli_sync(data, opts={
    ..@fbr.BrotliOptions::default(),
    quality: 0,
  })
  let stream = @fbr.UnbrotliStream::new()
  let output : Array[FixedArray[Byte]] = []
  let finals : Array[Bool] = []
  stream.set_ondata((chunk, is_final) => {
    output.push(chunk)
    finals.push(is_final)
  })
  // q0 writes a non-final stored meta-block followed by the final empty
  // meta-block. Holding back the last compressed byte should still let the
  // decoder emit the stored meta-block payload before user finalization.
  stream.push(test_slice(compressed, 0, compressed.length() - 1))
  assert_true(output.length() > 0)
  assert_false(finals[0])
  let mut total = 0
  for i in 0..<output.length() {
    total += output[i].length()
  }
  assert_eq(total, data.length())
  stream.push(
    test_slice(compressed, compressed.length() - 1, compressed.length()),
    final_=true,
  )
  assert_true(finals[finals.length() - 1])
}

///|
/// Concatenate emitted chunks into a single buffer for comparison.
fn collect_bytes(chunks : Array[FixedArray[Byte]]) -> FixedArray[Byte] {
  let mut total = 0
  for i in 0..<chunks.length() {
    total += chunks[i].length()
  }
  let out = FixedArray::make(total, b'\x00')
  let mut offset = 0
  for i in 0..<chunks.length() {
    let chunk = chunks[i]
    if chunk.length() > 0 {
      chunk.blit_to(out, len=chunk.length(), src_offset=0, dst_offset=offset)
      offset += chunk.length()
    }
  }
  out
}

///|
fn bytes_eq(a : FixedArray[Byte], b : FixedArray[Byte]) -> Bool {
  if a.length() != b.length() {
    return false
  }
  for i in 0..<a.length() {
    if a[i] != b[i] {
      return false
    }
  }
  true
}

///|
/// Mildly repetitive payload so quality-11 compression emits back-references
/// (exercising the distance-ring rollback), not just stored literals.
fn sample_data(n : Int32) -> FixedArray[Byte] {
  let data = FixedArray::make(n, b'\x00')
  for i in 0..<n {
    data[i] = ((i * 7) & 0x3f).to_byte()
  }
  data
}

///|
test "UnbrotliStream matches one-shot output across every split point" {
  let data = sample_data(512)
  let compressed = @fbr.brotli_sync(data)
  // Decode the same stream split at every possible byte boundary; the
  // concatenated streamed output must always equal the original payload and
  // end with a final marker.
  for split in 0..<=compressed.length() {
    let stream = @fbr.UnbrotliStream::new()
    let output : Array[FixedArray[Byte]] = []
    let finals : Array[Bool] = []
    stream.set_ondata((chunk, is_final) => {
      output.push(chunk)
      finals.push(is_final)
    })
    stream.push(test_slice(compressed, 0, split))
    stream.push(test_slice(compressed, split, compressed.length()), final_=true)
    assert_true(bytes_eq(collect_bytes(output), data))
    assert_true(finals.length() > 0 && finals[finals.length() - 1])
  }
}

///|
test "UnbrotliStream decodes one byte at a time" {
  let data = sample_data(300)
  let compressed = @fbr.brotli_sync(data)
  let stream = @fbr.UnbrotliStream::new()
  let output : Array[FixedArray[Byte]] = []
  stream.set_ondata((chunk, _is_final) => output.push(chunk))
  for i in 0..<compressed.length() {
    let is_last = i + 1 == compressed.length()
    stream.push(test_slice(compressed, i, i + 1), final_=is_last)
  }
  assert_true(bytes_eq(collect_bytes(output), data))
}

///|
test "UnbrotliStream enforces max_input_size" {
  let data = sample_data(64)
  let compressed = @fbr.brotli_sync(data)
  let stream = @fbr.UnbrotliStream::new(opts={
    ..@fbr.UnbrotliOptions::default(),
    max_input_size: 2,
  })
  try stream.push(compressed) catch {
    _ => ()
  } noraise {
    _ => fail("expected max_input_size to be enforced")
  }
}

///|
test "UnbrotliStream rejects input after the stream finishes" {
  let data = sample_data(32)
  let compressed = @fbr.brotli_sync(data)
  let stream = @fbr.UnbrotliStream::new()
  stream.set_ondata((_chunk, _is_final) => ())
  stream.push(compressed, final_=true)
  // Empty trailing pushes are accepted.
  stream.push(FixedArray::make(0, b'\x00'))
  // Any non-empty input after completion is rejected.
  try stream.push(test_slice(compressed, 0, 1)) catch {
    _ => ()
  } noraise {
    _ => fail("expected push after finish to raise")
  }
}

///|
test "UnbrotliStream emits a final marker for empty input" {
  let empty = FixedArray::make(0, b'\x00')
  let compressed = @fbr.brotli_sync(empty)
  let stream = @fbr.UnbrotliStream::new()
  let output : Array[FixedArray[Byte]] = []
  let finals : Array[Bool] = []
  stream.set_ondata((chunk, is_final) => {
    output.push(chunk)
    finals.push(is_final)
  })
  stream.push(compressed, final_=true)
  assert_eq(collect_bytes(output).length(), 0)
  assert_true(finals.length() > 0 && finals[finals.length() - 1])
}

///|
test "UnbrotliStream rejects truncated input at finalization" {
  let data = sample_data(128)
  let compressed = @fbr.brotli_sync(data)
  let stream = @fbr.UnbrotliStream::new()
  stream.set_ondata((_chunk, _is_final) => ())
  // Feed only the first byte but declare it final: the stream cannot be
  // completed, so finalization must raise rather than silently truncate.
  try stream.push(test_slice(compressed, 0, 1), final_=true) catch {
    _ => ()
  } noraise {
    _ => fail("expected truncated final input to raise")
  }
}

///|
test "UnbrotliStream enters failed state after error and rejects trailing zero bytes" {
  let data = sample_data(64)
  let compressed = @fbr.brotli_sync(data)
  // After truncated finalization raises, subsequent pushes must still fail.
  let failed_stream = @fbr.UnbrotliStream::new()
  failed_stream.set_ondata((_chunk, _is_final) => ())
  try failed_stream.push(test_slice(compressed, 0, 1), final_=true) catch {
    _ => ()
  } noraise {
    _ => fail("expected truncated final input to raise")
  }
  try
    failed_stream.push(
      test_slice(compressed, 1, compressed.length()),
      final_=true,
    )
  catch {
    _ => ()
  } noraise {
    _ => fail("expected stream in failed state to reject further pushes")
  }
  // Trailing 0x00 byte inside same chunk is rejected just like unbrotli_sync.
  let trailing = @fbr.UnbrotliStream::new()
  trailing.set_ondata((_chunk, _is_final) => ())
  try trailing.push([0x06, 0x00], final_=true) catch {
    _ => ()
  } noraise {
    _ => fail("expected trailing 0x00 byte to be rejected")
  }
  // Negative max_output_size is rejected even on empty output.
  let neg_opts = @fbr.UnbrotliStream::new(opts={
    ..@fbr.UnbrotliOptions::default(),
    max_output_size: -1,
  })
  try neg_opts.push([0x06], final_=true) catch {
    _ => ()
  } noraise {
    _ => fail("expected negative max_output_size to be rejected")
  }
  // Reentrant push inside ondata is rejected.
  let reentrant = @fbr.UnbrotliStream::new()
  let mut reentrant_failed = false
  reentrant.set_ondata((_chunk, _is_final) => {
    try reentrant.push([0x06]) catch {
      _ => reentrant_failed = true
    } noraise {
      _ => ()
    }
  })
  reentrant.push(compressed, final_=true)
  assert_true(reentrant_failed)
  // Stream with no ondata callback succeeds cleanly.
  let silent = @fbr.UnbrotliStream::new()
  silent.push(compressed, final_=true)
}

///|
test "BrotliStream enforces max_input_size, copies chunks, and guards terminal states" {
  // Multi-chunk roundtrip with caller buffer mutation after non-final push.
  let stream = @fbr.BrotliStream::new()
  let output : Array[FixedArray[Byte]] = []
  let finals : Array[Bool] = []
  stream.set_ondata((chunk, is_final) => {
    output.push(chunk)
    finals.push(is_final)
  })
  let chunk1 : FixedArray[Byte] = [b'h', b'e', b'l', b'l', b'o']
  let chunk2 : FixedArray[Byte] = [b' ', b'w', b'o', b'r', b'l', b'd']
  stream.push(chunk1)
  // Mutate caller's chunk1 buffer before finalization.
  chunk1[0] = b'X'
  stream.push(chunk2, final_=true)
  assert_eq(output.length(), 1)
  assert_true(finals[0])
  let decoded = @fbr.unbrotli_sync(output[0])
  assert_true(
    bytes_eq(decoded, [
      b'h', b'e', b'l', b'l', b'o', b' ', b'w', b'o', b'r', b'l', b'd',
    ]),
  )
  // Pushing non-empty data after finish must fail.
  try stream.push([b'!']) catch {
    _ => ()
  } noraise {
    _ => fail("expected push after finish to raise")
  }
  // Non-final push enforces max_input_size immediately and enters failed state.
  let capped = @fbr.BrotliStream::new(opts={
    ..@fbr.BrotliOptions::default(),
    max_input_size: 4,
  })
  capped.push([b'a', b'b'])
  try capped.push([b'c', b'd', b'e']) catch {
    _ => ()
  } noraise {
    _ => fail("expected non-final push exceeding max_input_size to raise")
  }
  try capped.push(FixedArray::make(0, b'\x00'), final_=true) catch {
    _ => ()
  } noraise {
    _ => fail("expected failed BrotliStream to reject subsequent pushes")
  }
  // Invalid options fail immediately on first push.
  let bad_opts = @fbr.BrotliStream::new(opts={
    ..@fbr.BrotliOptions::default(),
    quality: 99,
  })
  try bad_opts.push([b'a']) catch {
    _ => ()
  } noraise {
    _ => fail("expected invalid options to raise on first push")
  }
  // Reentrant push inside ondata is rejected.
  let reentrant = @fbr.BrotliStream::new()
  let mut reentrant_failed = false
  reentrant.set_ondata((_chunk, _is_final) => {
    try reentrant.push([b'z']) catch {
      _ => reentrant_failed = true
    } noraise {
      _ => ()
    }
  })
  reentrant.push([b'a', b'b', b'c'], final_=true)
  assert_true(reentrant_failed)
  // Stream with no ondata callback succeeds cleanly.
  let silent = @fbr.BrotliStream::new()
  silent.push([b'a', b'b', b'c'], final_=true)
}

///|
test "UnbrotliStream handles multi-metablock streams with O(1) output rollback" {
  // Build a genuine 5-metablock uncompressed Brotli stream (5 × 16,384 bytes =
  // 81,920 bytes > 65,536 compact threshold, plus final empty meta-block) so
  // mid-stream incomplete meta-blocks roll back with `saved_output_len > 0`
  // and exercise both `compact_input` self-blit and >64 KiB shrink paths.
  let block_len = 16384
  let num_blocks = 5
  let payload = FixedArray::make(block_len * num_blocks, b'\x00')
  let mut seed : UInt32 = 12345
  for i in 0..<payload.length() {
    seed = seed * 1664525U + 1013904223U
    payload[i] = (seed >> 24).reinterpret_as_int().to_byte()
  }
  // 3-byte header per 16,384-byte non-final uncompressed meta-block + 1-byte
  // final empty meta-block (0x03).
  let compressed = FixedArray::make(num_blocks * (3 + block_len) + 1, b'\x00')
  let mut dst = 0
  for b in 0..<num_blocks {
    if b == 0 {
      // WBITS=16 (0), ISLAST=0 (0), MNIBBLES=0 (00), MLEN-1=0x3fff (16b),
      // ISUNCOMPRESSED=1 (1), 3 zero pad bits => [0xf0, 0xff, 0x13].
      compressed[dst] = b'\xf0'
      compressed[dst + 1] = b'\xff'
      compressed[dst + 2] = b'\x13'
    } else {
      // Byte-aligned: ISLAST=0 (0), MNIBBLES=0 (00), MLEN-1=0x3fff (16b),
      // ISUNCOMPRESSED=1 (1), 4 zero pad bits => [0xf8, 0xff, 0x09].
      compressed[dst] = b'\xf8'
      compressed[dst + 1] = b'\xff'
      compressed[dst + 2] = b'\x09'
    }
    dst += 3
    payload.blit_to(
      compressed,
      len=block_len,
      src_offset=b * block_len,
      dst_offset=dst,
    )
    dst += block_len
  }
  compressed[dst] = b'\x03' // ISLAST=1, ISLASTEMPTY=1

  let stream = @fbr.UnbrotliStream::new()
  let output : Array[FixedArray[Byte]] = []
  let finals : Array[Bool] = []
  stream.set_ondata((chunk, is_final) => {
    output.push(chunk)
    finals.push(is_final)
  })
  // Feed in varying chunk sizes so each meta-block spans multiple pushes and
  // triggers partial-metablock rollback while earlier meta-blocks are retained.
  let steps : FixedArray[Int32] = [13, 37, 251, 4096, 17, 7000, 1024]
  let mut offset = 0
  let mut step_idx = 0
  while offset < compressed.length() {
    let step = steps[step_idx % steps.length()]
    step_idx += 1
    let end = if offset + step < compressed.length() {
      offset + step
    } else {
      compressed.length()
    }
    let is_last = end == compressed.length()
    stream.push(test_slice(compressed, offset, end), final_=is_last)
    offset = end
  }
  // Must have emitted multiple non-final chunks before the final chunk.
  assert_true(output.length() > 3)
  assert_eq(finals.length(), output.length())
  assert_false(finals[0])
  assert_true(finals[finals.length() - 1])
  assert_true(bytes_eq(collect_bytes(output), payload))

  // Pass 2: push a > 64 KiB (70,000-byte) non-final chunk so `self.input`
  // grows to 131,072 > 65,536 and exercises the `remaining > 0` shrink path
  // inside `compact_input`, plus O(1) rollback of block 4 at `saved_output_len
  // = 65,536`.
  let shrink_partial = @fbr.UnbrotliStream::new()
  let partial_out : Array[FixedArray[Byte]] = []
  let partial_finals : Array[Bool] = []
  shrink_partial.set_ondata((chunk, is_final) => {
    partial_out.push(chunk)
    partial_finals.push(is_final)
  })
  shrink_partial.push(test_slice(compressed, 0, 70000))
  assert_true(partial_out.length() >= 4)
  assert_false(partial_finals[partial_finals.length() - 1])
  shrink_partial.push(
    test_slice(compressed, 70000, compressed.length()),
    final_=true,
  )
  assert_true(partial_finals[partial_finals.length() - 1])
  assert_true(bytes_eq(collect_bytes(partial_out), payload))

  // Pass 3: push all 5 data meta-blocks in one > 64 KiB non-final chunk
  // (81,935 bytes, stopping right before the 1-byte final empty meta-block)
  // so `compact_input` hits the `remaining == 0 && input.length() > 65536`
  // shrink branch.
  let shrink_empty = @fbr.UnbrotliStream::new()
  let empty_out : Array[FixedArray[Byte]] = []
  let empty_finals : Array[Bool] = []
  shrink_empty.set_ondata((chunk, is_final) => {
    empty_out.push(chunk)
    empty_finals.push(is_final)
  })
  shrink_empty.push(test_slice(compressed, 0, compressed.length() - 1))
  assert_eq(empty_out.length(), num_blocks)
  assert_false(empty_finals[empty_finals.length() - 1])
  shrink_empty.push(
    test_slice(compressed, compressed.length() - 1, compressed.length()),
    final_=true,
  )
  assert_true(empty_finals[empty_finals.length() - 1])
  assert_true(bytes_eq(collect_bytes(empty_out), payload))
}

///|
test "UnbrotliStream emits decoded bytes mid-metablock before metablock ends" {
  // Compress a 12 KiB text payload into a single compressed meta-block.
  let seed : Bytes = b"The quick brown fox jumps over the lazy dog. Compression streaming test with English words, numbers 1234567890, and punctuation! "
  let payload = FixedArray::make(12288, b'\x00')
  for i in 0..<payload.length() {
    payload[i] = seed[i % seed.length()]
  }
  let compressed = @fbr.brotli_sync(payload, opts={
    ..@fbr.BrotliOptions::default(),
    quality: 5,
    window_bits: 10,
  })
  assert_true(compressed.length() > 40)
  // Feed the first ~60% of the single compressed stream (mid-metablock!).
  let mid = compressed.length() * 3 / 5
  let stream = @fbr.UnbrotliStream::new()
  let output : Array[FixedArray[Byte]] = []
  let finals : Array[Bool] = []
  stream.set_ondata((chunk, is_final) => {
    output.push(chunk)
    finals.push(is_final)
  })
  stream.push(test_slice(compressed, 0, mid))
  // Must have emitted partial decoded bytes BEFORE the meta-block finished!
  let emitted_mid = collect_bytes(output)
  assert_true(emitted_mid.length() > 0)
  assert_true(emitted_mid.length() < payload.length())
  assert_false(finals[finals.length() - 1])
  for i in 0..<emitted_mid.length() {
    assert_eq(emitted_mid[i], payload[i])
  }
  // Feed the rest and verify the full reconstructed payload matches exactly.
  stream.push(test_slice(compressed, mid, compressed.length()), final_=true)
  assert_true(finals[finals.length() - 1])
  assert_true(bytes_eq(collect_bytes(output), payload))
}

///|
test "UnbrotliStream handles sliding-window wrap-around with WBITS=10 across varied payloads and 1-byte pushes" {
  // Build a >10 KiB payload (>10x the 1024-byte window) combining:
  // - English prose (triggers RFC 7932 static dictionary + transforms + UTF-8 contexts)
  // - Long repetitive runs (triggers overlapping copies > window_size)
  // - Pseudo-random bytes (triggers literals across wrap boundaries)
  let prose : Bytes = b"In addition to the development of the software, the implementation provides streaming decompression with a bounded sliding window. "
  let payload = FixedArray::make(10500, b'\x00')
  let mut pos = 0
  // 0..3500: English prose with small variations
  while pos < 3500 {
    payload[pos] = prose[pos % prose.length()]
    pos += 1
  }
  // 3500..6500: 3000-byte periodic run of length 7 (overlapping copy > 1024)
  let pat : Bytes = b"abcdefg"
  while pos < 6500 {
    payload[pos] = pat[(pos - 3500) % pat.length()]
    pos += 1
  }
  // 6500..8500: 2000-byte single-byte RLE run (distance=1 copy > 1024)
  while pos < 8500 {
    payload[pos] = b'Z'
    pos += 1
  }
  // 8500..10500: pseudo-random + prose tail
  let mut rng : UInt32 = 0x9e3779b9U
  while pos < 10500 {
    if pos < 9500 {
      rng = rng * 1664525U + 1013904223U
      payload[pos] = (rng >> 24).reinterpret_as_int().to_byte()
    } else {
      payload[pos] = prose[pos % prose.length()]
    }
    pos += 1
  }

  for q in [2, 5, 9, 11] {
    let compressed = @fbr.brotli_sync(payload, opts={
      ..@fbr.BrotliOptions::default(),
      quality: q,
      window_bits: 10,
    })
    assert_true(bytes_eq(@fbr.unbrotli_sync(compressed), payload))

    // Stream 1 byte at a time (exercises incremental state machine without O(N^2) re-decode)
    let stream1 = @fbr.UnbrotliStream::new()
    let out1 : Array[FixedArray[Byte]] = []
    let finals1 : Array[Bool] = []
    stream1.set_ondata((chunk, is_final) => {
      out1.push(chunk)
      finals1.push(is_final)
    })
    for i in 0..<compressed.length() {
      stream1.push(
        test_slice(compressed, i, i + 1),
        final_=i + 1 == compressed.length(),
      )
    }
    assert_true(finals1.length() > 0 && finals1[finals1.length() - 1])
    assert_true(bytes_eq(collect_bytes(out1), payload))

    // Stream in irregular chunk sizes (prime sizes)
    let stream2 = @fbr.UnbrotliStream::new()
    let out2 : Array[FixedArray[Byte]] = []
    let finals2 : Array[Bool] = []
    stream2.set_ondata((chunk, is_final) => {
      out2.push(chunk)
      finals2.push(is_final)
    })
    let steps : FixedArray[Int32] = [3, 7, 19, 53, 127, 2]
    let mut off = 0
    let mut si = 0
    while off < compressed.length() {
      let step = steps[si % steps.length()]
      si += 1
      let end = if off + step < compressed.length() {
        off + step
      } else {
        compressed.length()
      }
      stream2.push(
        test_slice(compressed, off, end),
        final_=end == compressed.length(),
      )
      off = end
    }
    assert_true(finals2.length() > 0 && finals2[finals2.length() - 1])
    assert_true(bytes_eq(collect_bytes(out2), payload))
  }
}

///|
test "UnbrotliStream skips multi-chunk metadata meta-block incrementally" {
  // Construct: WBITS=16 (0, 1b), ISLAST=0 (0, 1b), MNIBBLES=3 (11, 2b),
  // RESERVED=0 (0, 1b), MSKIPBYTES=1 (01, 2b), MSKIPLEN-1=200 (0xc8, 8b),
  // 1 zero pad bit -> 16 bits = 2 bytes header, followed by 201 metadata bytes,
  // followed by final empty meta-block (0x03).
  let meta_len = 201
  let raw = FixedArray::make(2 + meta_len + 1, b'\x00')
  // bits: 0 (WBITS=16), 0 (ISLAST), 11 (MNIBBLES=3), 0 (RES), 01 (MSKIPBYTES=1), 0xc8 (MSKIPLEN-1=200), 0 (pad)
  let hdr : Int32 = (0b11 << 2) | (0b01 << 5) | ((meta_len - 1) << 7)
  raw[0] = (hdr & 0xff).to_byte()
  raw[1] = ((hdr >> 8) & 0xff).to_byte()
  for i in 0..<meta_len {
    raw[2 + i] = ((i * 31) & 0xff).to_byte()
  }
  raw[2 + meta_len] = b'\x03'
  assert_eq(@fbr.unbrotli_sync(raw).length(), 0)

  let stream = @fbr.UnbrotliStream::new()
  let out : Array[FixedArray[Byte]] = []
  let finals : Array[Bool] = []
  stream.set_ondata((chunk, is_final) => {
    out.push(chunk)
    finals.push(is_final)
  })
  for i in 0..<raw.length() {
    stream.push(test_slice(raw, i, i + 1), final_=i + 1 == raw.length())
  }
  assert_eq(collect_bytes(out).length(), 0)
  assert_true(finals.length() == 1 && finals[0])
}
