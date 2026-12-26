///|
fn[T] assert_fbr_error(
  f : () -> T raise FbrError,
  expected : FbrErrorCode,
  message : String,
) -> Unit raise {
  try f() catch {
    FbrError(code~, ..) => assert_eq(code, expected)
  } noraise {
    _ => fail(message)
  }
}

///|
fn[T] capture_fbr_success(f : () -> T raise FbrError) -> T? {
  try f() catch {
    _ => None
  } noraise {
    value => Some(value)
  }
}

///|
fn assert_brotli_error(
  f : () -> FixedArray[Byte] raise FbrError,
  expected : FbrErrorCode,
) -> Unit raise {
  assert_fbr_error(f, expected, "expected Brotli FbrError")
}

///|
fn brotli_stored_baseline(
  input : FixedArray[Byte],
) -> FixedArray[Byte] raise FbrError {
  brotli_encode_uncompressed(input, {
    quality: 0,
    window_bits: 22,
    max_input_size: default_max_input_size,
  })
}

///|
test "brotli_sync q0 encodes empty stream" {
  let input : FixedArray[Byte] = []
  let compressed = brotli_sync(input, opts={
    quality: 0,
    window_bits: 16,
    max_input_size: default_max_input_size,
  })
  let decoded = @decode.unbrotli_sync(compressed)
  assert_eq(decoded.length(), 0)
}

///|
test "brotli_sync q0 round-trips small input" {
  let input : FixedArray[Byte] = [1, 2, 3, 4, 5, 0, 255]
  let compressed = brotli_sync(input, opts={
    quality: 0,
    window_bits: 16,
    max_input_size: default_max_input_size,
  })
  let decoded = @decode.unbrotli_sync(compressed)
  assert_eq(decoded.length(), input.length())
  for i in 0..<input.length() {
    assert_eq(decoded[i], input[i])
  }
}

///|
test "brotli_sync q0 and q1 compress low-quality periodic input" {
  let input = FixedArray::make(70000, b'\x00')
  for i in 0..<input.length() {
    input[i] = (i & 255).to_byte()
  }
  let stored = brotli_stored_baseline(input)
  let q0 = brotli_sync(input, opts={
    quality: 0,
    window_bits: 22,
    max_input_size: default_max_input_size,
  })
  let q1 = brotli_sync(input, opts={
    quality: 1,
    window_bits: 22,
    max_input_size: default_max_input_size,
  })
  assert_true(q0.length() < stored.length())
  assert_true(q1.length() < stored.length())
  let decoded0 = @decode.unbrotli_sync(q0)
  let decoded1 = @decode.unbrotli_sync(q1)
  assert_eq(decoded0.length(), input.length())
  assert_eq(decoded1.length(), input.length())
  for i in 0..<input.length() {
    assert_eq(decoded0[i], input[i])
    assert_eq(decoded1[i], input[i])
  }
}

///|
test "brotli_sync supports all standard window bits" {
  let input : FixedArray[Byte] = [42]
  for window_bits in 10..<=24 {
    let compressed = brotli_sync(input, opts={
      quality: 0,
      window_bits,
      max_input_size: default_max_input_size,
    })
    let decoded = @decode.unbrotli_sync(compressed)
    assert_eq(decoded.length(), 1)
    assert_eq(decoded[0], input[0])
  }
}

///|
test "brotli_sync q1 round-trips large input across meta-blocks" {
  let input = FixedArray::make(brotli_max_metablock_bytes + 17, b'\x00')
  for i in 0..<input.length() {
    input[i] = (i & 0xff).to_byte()
  }
  let compressed = brotli_sync(input, opts={
    quality: 1,
    window_bits: 22,
    max_input_size: default_max_input_size,
  })
  let decoded = @decode.unbrotli_sync(compressed)
  assert_eq(decoded.length(), input.length())
  assert_eq(decoded[0], input[0])
  assert_eq(
    decoded[brotli_max_metablock_bytes],
    input[brotli_max_metablock_bytes],
  )
  assert_eq(decoded[input.length() - 1], input[input.length() - 1])
}

///|
test "brotli_sync q2 compresses repeated byte with LZ77 copy" {
  let input = FixedArray::make(1024, b'A')
  let stored = brotli_stored_baseline(input)
  let q2 = brotli_sync(input, opts={
    quality: 2,
    window_bits: 22,
    max_input_size: default_max_input_size,
  })
  let q9 = brotli_sync(input, opts={
    quality: 9,
    window_bits: 22,
    max_input_size: default_max_input_size,
  })
  assert_true(q2.length() < stored.length())
  assert_true(q9.length() < stored.length())
  let decoded = @decode.unbrotli_sync(q2)
  assert_eq(decoded.length(), input.length())
  for i in 0..<decoded.length() {
    assert_eq(decoded[i], b'A')
  }
}

///|
test "brotli_sync q2 compresses short periodic input with LZ77 copy" {
  let input = FixedArray::make(1024, b'\x00')
  let pattern : FixedArray[Byte] = [b'A', b'B', b'C', b'D']
  for i in 0..<input.length() {
    input[i] = pattern[i & 3]
  }
  let stored = brotli_stored_baseline(input)
  let q2 = brotli_sync(input, opts={
    quality: 2,
    window_bits: 22,
    max_input_size: default_max_input_size,
  })
  let q9 = brotli_sync(input, opts={
    quality: 9,
    window_bits: 22,
    max_input_size: default_max_input_size,
  })
  assert_true(q2.length() < stored.length())
  assert_true(q9.length() < stored.length())
  let decoded = @decode.unbrotli_sync(q2)
  assert_eq(decoded.length(), input.length())
  for i in 0..<decoded.length() {
    assert_eq(decoded[i], input[i])
  }
}

///|
test "brotli_sync q2 compresses large 256-byte periodic input with one copy" {
  let input = FixedArray::make(70000, b'\x00')
  for i in 0..<input.length() {
    input[i] = (i & 255).to_byte()
  }
  let stored = brotli_stored_baseline(input)
  let q2 = brotli_sync(input, opts={
    quality: 2,
    window_bits: 22,
    max_input_size: default_max_input_size,
  })
  let q9 = brotli_sync(input, opts={
    quality: 9,
    window_bits: 22,
    max_input_size: default_max_input_size,
  })
  assert_true(q2.length() < 400)
  assert_true(q9.length() < 400)
  assert_true(q2.length() < stored.length())
  assert_true(q9.length() < stored.length())
  let decoded = @decode.unbrotli_sync(q9)
  assert_eq(decoded.length(), input.length())
  for i in 0..<decoded.length() {
    assert_eq(decoded[i], input[i])
  }
}

///|
test "brotli_sync q2 writes implicit last-distance commands" {
  let input = FixedArray::make(20, b'\x00')
  let pattern : FixedArray[Byte] = [b'A', b'B', b'C', b'D']
  for i in 0..<input.length() {
    input[i] = pattern[i & 3]
  }
  let command = brotli_make_encode_command_with_distance_mode(
    0, 4, 16, 4, true, false,
  )
  assert_false(brotli_command_uses_distance_symbol(command))
  let commands : Array[BrotliEncodeCommand] = []
  commands.push(command)
  let body = BrotliBitWriter::new(
    128 + input.length() * 4 + commands.length() * 8,
  )
  brotli_write_simple_lz77_metablock(body, input, commands, true, true)
  let encoded = BrotliBitWriter::new(16 + body.buf.length())
  brotli_encode_window_bits(encoded, 22)
  encoded.write_from_bits(body.buf, body.bit_pos)
  let decoded = @decode.unbrotli_sync(encoded.finish())
  assert_eq(decoded.length(), input.length())
  for i in 0..<decoded.length() {
    assert_eq(decoded[i], input[i])
  }
}

///|
test "brotli_sync q2 emits complex literal Huffman tree" {
  let input = FixedArray::make(1025, b'\x00')
  let pattern : FixedArray[Byte] = [b'A', b'B', b'C', b'D', b'E']
  for i in 0..<input.length() {
    input[i] = pattern[i % pattern.length()]
  }
  let stored = brotli_stored_baseline(input)
  let q2 = brotli_sync(input, opts={
    quality: 2,
    window_bits: 22,
    max_input_size: default_max_input_size,
  })
  assert_true(q2.length() < stored.length())
  let decoded = @decode.unbrotli_sync(q2)
  assert_eq(decoded.length(), input.length())
  for i in 0..<decoded.length() {
    assert_eq(decoded[i], input[i])
  }
}

///|
test "brotli_sync q2 compresses literal prefix then copied suffix" {
  let input = FixedArray::make(1024, b'\x00')
  input[0] = b'X'
  let pattern : FixedArray[Byte] = [b'A', b'B', b'C']
  for i in 1..<input.length() {
    input[i] = pattern[(i - 1) % 3]
  }
  let stored = brotli_stored_baseline(input)
  let q2 = brotli_sync(input, opts={
    quality: 2,
    window_bits: 22,
    max_input_size: default_max_input_size,
  })
  assert_true(q2.length() < stored.length())
  let decoded = @decode.unbrotli_sync(q2)
  assert_eq(decoded.length(), input.length())
  for i in 0..<decoded.length() {
    assert_eq(decoded[i], input[i])
  }
}

///|
test "brotli_sync q2 compresses multiple small alphabet copies" {
  let input = FixedArray::make(1207, b'\x00')
  let prefix : FixedArray[Byte] = [b'A', b'B', b'C', b'A', b'B', b'C', b'X']
  for i in 0..<prefix.length() {
    input[i] = prefix[i]
  }
  let pattern : FixedArray[Byte] = [b'A', b'B', b'C', b'A', b'B', b'C']
  for i in prefix.length()..<input.length() {
    input[i] = pattern[(i - prefix.length()) % pattern.length()]
  }
  let stored = brotli_stored_baseline(input)
  let q2 = brotli_sync(input, opts={
    quality: 2,
    window_bits: 22,
    max_input_size: default_max_input_size,
  })
  assert_true(q2.length() < stored.length())
  let decoded = @decode.unbrotli_sync(q2)
  assert_eq(decoded.length(), input.length())
  for i in 0..<decoded.length() {
    assert_eq(decoded[i], input[i])
  }
}

///|
test "brotli_sync q2 emits complex command Huffman tree" {
  let input = FixedArray::make(1400, b'\x00')
  let alphabet : FixedArray[Byte] = [b'A', b'B', b'C', b'D']
  let mut state = 17
  for chunk in 0..<200 {
    let offset = chunk * 7
    input[offset] = b'A'
    input[offset + 1] = b'B'
    input[offset + 2] = b'C'
    input[offset + 3] = b'A'
    input[offset + 4] = b'B'
    input[offset + 5] = b'C'
    input[offset + 6] = alphabet[state % 4]
    state = (state * 73 + 41) % 257
  }
  let stored = brotli_stored_baseline(input)
  let q2 = brotli_sync(input, opts={
    quality: 2,
    window_bits: 22,
    max_input_size: default_max_input_size,
  })
  let q9 = brotli_sync(input, opts={
    quality: 9,
    window_bits: 22,
    max_input_size: default_max_input_size,
  })
  assert_true(q2.length() < stored.length())
  assert_true(q9.length() < stored.length())
  let decoded = @decode.unbrotli_sync(q2)
  assert_eq(decoded.length(), input.length())
  for i in 0..<decoded.length() {
    assert_eq(decoded[i], input[i])
  }
}

///|
test "brotli_sync q2 compresses low alphabet literal chunks" {
  let input = FixedArray::make(4096, b'\x00')
  for i in 0..<input.length() {
    let mixed = (i * 73 + i / 31 * 19 + i / 997 * 11) & 31
    input[i] = (mixed + 65).to_byte()
  }
  assert_true(brotli_count_unique_literals_up_to(input, 64) <= 64)
  let stored = brotli_stored_baseline(input)
  let q2 = brotli_sync(input, opts={
    quality: 2,
    window_bits: 22,
    max_input_size: default_max_input_size,
  })
  assert_true(q2.length() < stored.length())
  let decoded = @decode.unbrotli_sync(q2)
  assert_eq(decoded.length(), input.length())
  for i in 0..<decoded.length() {
    assert_eq(decoded[i], input[i])
  }
}

///|
test "brotli_sync q2 compresses skewed high alphabet literal chunks" {
  let input = FixedArray::make(8192, b'\x00')
  for i in 0..<128 {
    input[i] = i.to_byte()
  }
  let common : FixedArray[Byte] = [b' ', b'e', b't', b'a', b'o', b'n']
  let mut state = 37
  for i in 128..<input.length() {
    state = (state * 73 + 19) % 9973
    input[i] = if state % 8 == 0 {
      (state % 128).to_byte()
    } else {
      common[state % common.length()]
    }
  }
  assert_true(brotli_count_unique_literals_up_to(input, 64) > 64)
  match brotli_build_literal_only_command(input) {
    Some(_) => ()
    None => fail("expected high-alphabet literal-only candidate")
  }
  let stored = brotli_stored_baseline(input)
  let q2 = brotli_sync(input, opts={
    quality: 2,
    window_bits: 22,
    max_input_size: default_max_input_size,
  })
  assert_true(q2.length() < stored.length())
  let decoded = @decode.unbrotli_sync(q2)
  assert_eq(decoded.length(), input.length())
  for i in 0..<decoded.length() {
    assert_eq(decoded[i], input[i])
  }
}

///|
test "brotli_sync q2 splits literal-only blocks" {
  let input = FixedArray::make(8192, b'\x00')
  for i in 0..<4096 {
    input[i] = (97 + i % 4).to_byte()
  }
  let mut state = 12345
  for i in 4096..<input.length() {
    state = (state * 73 + 41) % 9973
    input[i] = (32 + state % 95).to_byte()
  }
  assert_eq(brotli_best_split_literal_point(input), 4096)
  let single = brotli_write_best_lz77_metablock(
    input,
    brotli_build_literal_only_command(input).unwrap(),
    true,
    2,
    true,
    0,
    0,
  )
  let split = match brotli_try_split_literal_only_metablock(input, true, None) {
    Some(candidate) => candidate
    None => fail("expected split literal candidate")
  }
  assert_true(split.bit_pos < single.bit_pos)
  match
    brotli_build_simple_lz77_commands(
      input,
      brotli_natural_hash_config_for_quality(2),
    ) {
    Some(commands) => assert_true(brotli_commands_copy_bytes(commands) > 1000)
    None => fail("expected natural long-match candidate")
  }
  let stored = brotli_stored_baseline(input)
  let q2 = brotli_sync(input, opts={
    quality: 2,
    window_bits: 22,
    max_input_size: default_max_input_size,
  })
  assert_true(q2.length() < stored.length())
  let decoded = @decode.unbrotli_sync(q2)
  assert_eq(decoded.length(), input.length())
  for i in 0..<decoded.length() {
    assert_eq(decoded[i], input[i])
  }

  let flat = FixedArray::make(4096, b'a')
  assert_eq(brotli_best_split_literal_point(flat), 0)
}

///|
test "brotli_sync q2 splits LZ77 command literal blocks" {
  let input = FixedArray::make(8320, b'\x00')
  for i in 0..<4096 {
    input[i] = (97 + i % 4).to_byte()
  }
  for i in 4096..<4224 {
    input[i] = input[i - 4096]
  }
  let mut state = 12345
  for i in 4224..<input.length() {
    state = (state * 73 + 41) % 9973
    input[i] = (32 + state % 95).to_byte()
  }
  let commands : Array[BrotliEncodeCommand] = []
  commands.push(brotli_make_encode_command(0, 4096, 128, 4096, true))
  commands.push(brotli_make_encode_command(4224, 4096, 0, 1, false))
  assert_eq(brotli_best_command_literal_split_point(input, commands), 4096)
  let weighted = BrotliBitWriter::new(
    128 + input.length() * 4 + commands.length() * 8,
  )
  brotli_write_simple_lz77_metablock(weighted, input, commands, true, true)
  let split = match
    brotli_write_split_lz77_metablock(input, commands, 4096, true) {
    Some(candidate) => candidate
    None => fail("expected split LZ77 candidate")
  }
  assert_true(split.bit_pos < weighted.bit_pos)
  let encoded = BrotliBitWriter::new(16 + split.buf.length())
  brotli_encode_window_bits(encoded, 22)
  encoded.write_from_bits(split.buf, split.bit_pos)
  let decoded = @decode.unbrotli_sync(encoded.finish())
  assert_eq(decoded.length(), input.length())
  for i in 0..<decoded.length() {
    assert_eq(decoded[i], input[i])
  }
}

///|
test "brotli_sync splits LZ77 command blocks by command histograms" {
  let input = FixedArray::make(5124, b'\x00')
  for i in 0..<input.length() {
    input[i] = (97 + i % 4).to_byte()
  }
  let commands : Array[BrotliEncodeCommand] = []
  let mut offset = 0
  for _ in 0..<256 {
    let insert_length = if offset == 0 { 4 } else { 0 }
    commands.push(brotli_make_encode_command(offset, insert_length, 4, 4, true))
    offset += insert_length + 4
  }
  for _ in 0..<256 {
    commands.push(brotli_make_encode_command(offset, 0, 16, 4, true))
    offset += 16
  }
  assert_eq(offset, input.length())
  assert_eq(brotli_best_command_block_split_point_with_saving(commands).0, 256)
  let weighted = BrotliBitWriter::new(
    128 + input.length() * 4 + commands.length() * 8,
  )
  brotli_write_simple_lz77_metablock(weighted, input, commands, true, true)
  let split = match
    brotli_write_command_split_lz77_metablock(input, commands, 256, true) {
    Some(candidate) => candidate
    None => fail("expected command block split candidate")
  }
  assert_true(split.bit_pos < weighted.bit_pos)
  let best = brotli_write_best_lz77_metablock(
    input, commands, true, 9, false, 0, 0,
  )
  assert_eq(best.bit_pos, split.bit_pos)
  let encoded = BrotliBitWriter::new(16 + split.buf.length())
  brotli_encode_window_bits(encoded, 22)
  encoded.write_from_bits(split.buf, split.bit_pos)
  let decoded = @decode.unbrotli_sync(encoded.finish())
  assert_eq(decoded.length(), input.length())
  for i in 0..<decoded.length() {
    assert_eq(decoded[i], input[i])
  }
}

///|
test "brotli_sync splits LZ77 literal and command blocks together" {
  let input = FixedArray::make(7168, b'\x00')
  let commands : Array[BrotliEncodeCommand] = []
  let first_pattern : FixedArray[Byte] = [b'a', b'b', b'c', b'd']
  let second_pattern : FixedArray[Byte] = [b'w', b'x', b'y', b'z']
  let mut offset = 0
  for _ in 0..<256 {
    for i in 0..<4 {
      input[offset + i] = first_pattern[i]
      input[offset + 4 + i] = first_pattern[i]
    }
    commands.push(brotli_make_encode_command(offset, 4, 4, 4, true))
    offset += 8
  }
  for _ in 0..<256 {
    for repeat in 0..<5 {
      for i in 0..<4 {
        input[offset + repeat * 4 + i] = second_pattern[i]
      }
    }
    commands.push(brotli_make_encode_command(offset, 4, 16, 4, true))
    offset += 20
  }
  assert_eq(offset, input.length())
  assert_eq(brotli_best_command_literal_split_point(input, commands), 1024)
  assert_eq(brotli_best_command_block_split_point_with_saving(commands).0, 256)
  let weighted = BrotliBitWriter::new(
    128 + input.length() * 4 + commands.length() * 8,
  )
  brotli_write_simple_lz77_metablock(weighted, input, commands, true, true)
  let literal_split = match
    brotli_write_split_lz77_metablock(input, commands, 1024, true) {
    Some(candidate) => candidate
    None => fail("expected literal block split candidate")
  }
  let command_split = match
    brotli_write_command_split_lz77_metablock(input, commands, 256, true) {
    Some(candidate) => candidate
    None => fail("expected command block split candidate")
  }
  let joint_split = match
    brotli_write_literal_command_split_lz77_metablock(
      input, commands, 1024, 256, true,
    ) {
    Some(candidate) => candidate
    None => fail("expected joint literal/command block split candidate")
  }
  assert_true(joint_split.bit_pos < weighted.bit_pos)
  assert_true(joint_split.bit_pos < literal_split.bit_pos)
  assert_true(joint_split.bit_pos < command_split.bit_pos)
  let best = brotli_write_best_lz77_metablock(
    input, commands, true, 9, false, 0, 0,
  )
  assert_eq(best.bit_pos, joint_split.bit_pos)
  let encoded = BrotliBitWriter::new(16 + joint_split.buf.length())
  brotli_encode_window_bits(encoded, 22)
  encoded.write_from_bits(joint_split.buf, joint_split.bit_pos)
  let decoded = @decode.unbrotli_sync(encoded.finish())
  assert_eq(decoded.length(), input.length())
  for i in 0..<decoded.length() {
    assert_eq(decoded[i], input[i])
  }
}

///|
test "brotli_sync splits LZ77 distance blocks by distance histograms" {
  let input = FixedArray::make(2112, b'\x00')
  for i in 0..<input.length() {
    input[i] = (97 + i % 4).to_byte()
  }
  let commands : Array[BrotliEncodeCommand] = []
  let mut offset = 0
  for i in 0..<256 {
    let insert_length = if i == 0 { 64 } else { 0 }
    commands.push(brotli_make_encode_command(offset, insert_length, 4, 4, true))
    offset += insert_length + 4
  }
  for _ in 0..<256 {
    commands.push(brotli_make_encode_command(offset, 0, 4, 64, true))
    offset += 4
  }
  assert_eq(offset, input.length())
  assert_eq(brotli_best_distance_block_split_point_with_saving(commands).0, 256)
  let weighted = BrotliBitWriter::new(
    128 + input.length() * 4 + commands.length() * 8,
  )
  brotli_write_simple_lz77_metablock(weighted, input, commands, true, true)
  let split = match
    brotli_write_distance_split_lz77_metablock(input, commands, 256, true) {
    Some(candidate) => candidate
    None => fail("expected distance block split candidate")
  }
  assert_true(split.bit_pos < weighted.bit_pos)
  let best = brotli_write_best_lz77_metablock(
    input, commands, true, 9, false, 0, 0,
  )
  assert_eq(best.bit_pos, split.bit_pos)
  let encoded = BrotliBitWriter::new(16 + split.buf.length())
  brotli_encode_window_bits(encoded, 22)
  encoded.write_from_bits(split.buf, split.bit_pos)
  let decoded = @decode.unbrotli_sync(encoded.finish())
  assert_eq(decoded.length(), input.length())
  for i in 0..<decoded.length() {
    assert_eq(decoded[i], input[i])
  }
}

///|
test "brotli_sync splits LZ77 literal and distance blocks together" {
  let input = FixedArray::make(4096, b'\x00')
  let commands : Array[BrotliEncodeCommand] = []
  let first_pattern : FixedArray[Byte] = [b'a', b'b', b'c', b'd']
  let second_pattern : FixedArray[Byte] = [b'w', b'x', b'y', b'z']
  let mut offset = 0
  for _ in 0..<256 {
    for i in 0..<4 {
      input[offset + i] = first_pattern[i]
      input[offset + 4 + i] = first_pattern[i]
    }
    commands.push(brotli_make_encode_command(offset, 4, 4, 4, true))
    offset += 8
  }
  for _ in 0..<256 {
    for i in 0..<4 {
      input[offset + i] = second_pattern[i]
      input[offset + 4 + i] = input[offset + 4 + i - 64]
    }
    commands.push(brotli_make_encode_command(offset, 4, 4, 64, true))
    offset += 8
  }
  assert_eq(offset, input.length())
  assert_eq(brotli_best_command_literal_split_point(input, commands), 1024)
  assert_eq(brotli_best_distance_block_split_point_with_saving(commands).0, 256)
  let weighted = BrotliBitWriter::new(
    128 + input.length() * 4 + commands.length() * 8,
  )
  brotli_write_simple_lz77_metablock(weighted, input, commands, true, true)
  let literal_split = match
    brotli_write_split_lz77_metablock(input, commands, 1024, true) {
    Some(candidate) => candidate
    None => fail("expected literal block split candidate")
  }
  let distance_split = match
    brotli_write_distance_split_lz77_metablock(input, commands, 256, true) {
    Some(candidate) => candidate
    None => fail("expected distance block split candidate")
  }
  let joint_split = match
    brotli_write_literal_distance_split_lz77_metablock(
      input, commands, 1024, 256, true,
    ) {
    Some(candidate) => candidate
    None => fail("expected joint literal/distance block split candidate")
  }
  assert_true(joint_split.bit_pos < weighted.bit_pos)
  assert_true(joint_split.bit_pos < literal_split.bit_pos)
  assert_true(joint_split.bit_pos < distance_split.bit_pos)
  let best = brotli_write_best_lz77_metablock(
    input, commands, true, 9, false, 0, 0,
  )
  assert_eq(best.bit_pos, joint_split.bit_pos)
  let encoded = BrotliBitWriter::new(16 + joint_split.buf.length())
  brotli_encode_window_bits(encoded, 22)
  encoded.write_from_bits(joint_split.buf, joint_split.bit_pos)
  let decoded = @decode.unbrotli_sync(encoded.finish())
  assert_eq(decoded.length(), input.length())
  for i in 0..<decoded.length() {
    assert_eq(decoded[i], input[i])
  }
}

///|
test "brotli_sync splits LZ77 command and distance blocks together" {
  let input = FixedArray::make(5184, b'\x00')
  for i in 0..<input.length() {
    input[i] = (97 + i % 4).to_byte()
  }
  let commands : Array[BrotliEncodeCommand] = []
  let mut offset = 0
  for i in 0..<256 {
    let insert_length = if i == 0 { 64 } else { 0 }
    commands.push(brotli_make_encode_command(offset, insert_length, 4, 4, true))
    offset += insert_length + 4
  }
  for _ in 0..<256 {
    commands.push(brotli_make_encode_command(offset, 0, 16, 64, true))
    offset += 16
  }
  assert_eq(offset, input.length())
  assert_eq(brotli_best_command_block_split_point_with_saving(commands).0, 256)
  assert_eq(brotli_best_distance_block_split_point_with_saving(commands).0, 256)
  let weighted = BrotliBitWriter::new(
    128 + input.length() * 4 + commands.length() * 8,
  )
  brotli_write_simple_lz77_metablock(weighted, input, commands, true, true)
  let command_split = match
    brotli_write_command_split_lz77_metablock(input, commands, 256, true) {
    Some(candidate) => candidate
    None => fail("expected command block split candidate")
  }
  let distance_split = match
    brotli_write_distance_split_lz77_metablock(input, commands, 256, true) {
    Some(candidate) => candidate
    None => fail("expected distance block split candidate")
  }
  let joint_split = match
    brotli_write_command_distance_split_lz77_metablock(
      input, commands, 256, 256, true,
    ) {
    Some(candidate) => candidate
    None => fail("expected joint command/distance block split candidate")
  }
  assert_true(joint_split.bit_pos < weighted.bit_pos)
  assert_true(joint_split.bit_pos < command_split.bit_pos)
  assert_true(joint_split.bit_pos < distance_split.bit_pos)
  let best = brotli_write_best_lz77_metablock(
    input, commands, true, 9, false, 0, 0,
  )
  assert_eq(best.bit_pos, joint_split.bit_pos)
  let encoded = BrotliBitWriter::new(16 + joint_split.buf.length())
  brotli_encode_window_bits(encoded, 22)
  encoded.write_from_bits(joint_split.buf, joint_split.bit_pos)
  let decoded = @decode.unbrotli_sync(encoded.finish())
  assert_eq(decoded.length(), input.length())
  for i in 0..<decoded.length() {
    assert_eq(decoded[i], input[i])
  }
}

///|
test "brotli_sync q2 writes UTF-8 context literal trees" {
  let input = FixedArray::make(4096, b'e')
  let previous_1 = FixedArray::make(16, 0)
  let previous_2 = FixedArray::make(16, 0)
  let found = FixedArray::make(16, false)
  for p2 in 0..<256 {
    for p1 in 0..<256 {
      let tree = brotli_utf8_context_tree16(
        brotli_literal_context_id(2, p1, p2),
      )
      if !found[tree] {
        previous_1[tree] = p1
        previous_2[tree] = p2
        found[tree] = true
      }
    }
  }
  for tree in 0..<16 {
    assert_true(found[tree])
  }
  let mut offset = 0
  while offset + 48 <= input.length() {
    for tree in 0..<16 {
      input[offset] = previous_2[tree].to_byte()
      input[offset + 1] = previous_1[tree].to_byte()
      input[offset + 2] = (97 + tree % 16).to_byte()
      offset += 3
    }
  }
  let commands : Array[BrotliEncodeCommand] = []
  commands.push(brotli_make_encode_command(0, input.length(), 0, 0, false))
  let weighted = BrotliBitWriter::new(
    128 + input.length() * 4 + commands.length() * 8,
  )
  brotli_write_simple_lz77_metablock(weighted, input, commands, true, true)
  let context = match
    brotli_write_context_lz77_metablock(input, commands, true, 0, 0) {
    Some(candidate) => candidate
    None => fail("expected UTF-8 context candidate")
  }
  assert_true(context.bit_pos < weighted.bit_pos)
  let context4 = match
    brotli_write_context4_lz77_metablock(input, commands, true, 0, 0) {
    Some(candidate) => candidate
    None => fail("expected four-tree UTF-8 context candidate")
  }
  assert_true(context4.bit_pos < context.bit_pos)
  inspect(brotli_utf8_context_tree8(0), content="0")
  inspect(brotli_utf8_context_tree8(12), content="2")
  inspect(brotli_utf8_context_tree8(56), content="6")
  inspect(brotli_utf8_context_tree16(0), content="0")
  inspect(brotli_utf8_context_tree16(12), content="3")
  inspect(brotli_utf8_context_tree16(56), content="14")
  let context8 = match
    brotli_write_context8_lz77_metablock(input, commands, true, 0, 0) {
    Some(candidate) => candidate
    None => fail("expected eight-tree UTF-8 context candidate")
  }
  assert_true(context8.bit_pos > 0)
  let context16 = match
    brotli_write_context16_lz77_metablock(input, commands, true, 0, 0) {
    Some(candidate) => candidate
    None => fail("expected sixteen-tree UTF-8 context candidate")
  }
  assert_true(context16.bit_pos > 0)
  let best_with_contexts = brotli_write_best_lz77_metablock(
    input, commands, true, 5, true, 0, 0,
  )
  let best_without_contexts = brotli_write_best_lz77_metablock(
    input, commands, true, 5, false, 0, 0,
  )
  assert_true(best_with_contexts.bit_pos > 0)
  let prefix : FixedArray[Byte] = [0xC3, 0xA9]
  let combined = BrotliBitWriter::new(
    32 + prefix.length() + best_without_contexts.buf.length(),
  )
  brotli_encode_window_bits(combined, 22)
  brotli_write_uncompressed_metablock(combined, prefix, 0, prefix.length())
  // A context-free second meta-block remains valid even when the decoder's
  // previous literal bytes come from an earlier meta-block.
  combined.write_from_bits(
    best_without_contexts.buf,
    best_without_contexts.bit_pos,
  )
  let decoded_combined = @decode.unbrotli_sync(combined.finish())
  assert_eq(decoded_combined.length(), prefix.length() + input.length())
  for i in 0..<prefix.length() {
    assert_eq(decoded_combined[i], prefix[i])
  }
  for i in 0..<input.length() {
    assert_eq(decoded_combined[prefix.length() + i], input[i])
  }
  let encoded = BrotliBitWriter::new(16 + context.buf.length())
  brotli_encode_window_bits(encoded, 22)
  encoded.write_from_bits(context.buf, context.bit_pos)
  let decoded = @decode.unbrotli_sync(encoded.finish())
  assert_eq(decoded.length(), input.length())
  for i in 0..<decoded.length() {
    assert_eq(decoded[i], input[i])
  }
  let encoded4 = BrotliBitWriter::new(16 + context4.buf.length())
  brotli_encode_window_bits(encoded4, 22)
  encoded4.write_from_bits(context4.buf, context4.bit_pos)
  let decoded4 = @decode.unbrotli_sync(encoded4.finish())
  assert_eq(decoded4.length(), input.length())
  for i in 0..<decoded4.length() {
    assert_eq(decoded4[i], input[i])
  }
  let encoded8 = BrotliBitWriter::new(16 + context8.buf.length())
  brotli_encode_window_bits(encoded8, 22)
  encoded8.write_from_bits(context8.buf, context8.bit_pos)
  let decoded8 = @decode.unbrotli_sync(encoded8.finish())
  assert_eq(decoded8.length(), input.length())
  for i in 0..<decoded8.length() {
    assert_eq(decoded8[i], input[i])
  }
  let encoded16 = BrotliBitWriter::new(16 + context16.buf.length())
  brotli_encode_window_bits(encoded16, 22)
  encoded16.write_from_bits(context16.buf, context16.bit_pos)
  let decoded16 = @decode.unbrotli_sync(encoded16.finish())
  assert_eq(decoded16.length(), input.length())
  for i in 0..<decoded16.length() {
    assert_eq(decoded16[i], input[i])
  }
}

///|
test "brotli_sync q9 admits shorter high-quality matches" {
  let input = FixedArray::make(2600, b'\x00')
  let pattern : FixedArray[Byte] = [
    b'a', b'b', b'c', b'd', b'e', b'f', b'g', b'h', b'i', b'j', b'k', b'l',
  ]
  for block in 0..<200 {
    let offset = block * 13
    for i in 0..<pattern.length() {
      input[offset + i] = pattern[i]
    }
    input[offset + 12] = (block & 0xff).to_byte()
  }
  match
    brotli_build_simple_lz77_commands(
      input,
      brotli_natural_hash_config_for_quality(2),
    ) {
    Some(commands) => assert_true(brotli_commands_copy_bytes(commands) > 2000)
    None => fail("expected q2 natural candidate")
  }
  match
    brotli_build_simple_lz77_commands(
      input,
      brotli_high_quality_hash_config_for_quality(9),
    ) {
    Some(commands) => assert_true(brotli_commands_copy_bytes(commands) > 2000)
    None => fail("expected q9 high-quality candidate")
  }
}

///|
test "brotli_sync q10 bounded shortest-path candidate roundtrips" {
  let input = FixedArray::make(12000, b'\x00')
  let pattern : FixedArray[Byte] = [
    b'm', b'o', b'o', b'n', b'b', b'i', b't', b'-', b'b', b'r', b'o', b't', b'l',
    b'i', b'-', b'q', b'1', b'0', b'-', b'p', b'a', b'r', b's', b'e',
  ]
  for block in 0..<500 {
    let offset = block * pattern.length()
    for i in 0..<pattern.length() {
      input[offset + i] = pattern[i]
    }
    input[offset + pattern.length() - 1] = (block & 0xff).to_byte()
  }
  let config = brotli_four_byte_hash_config(
    brotli_high_quality_hash_config_for_quality(10),
  )
  let distance_cache : FixedArray[Int32] = [4, 11, 15, 16]
  match
    brotli_build_bounded_shortest_path_command_candidate(
      input, config, 0, 22, distance_cache,
    ) {
    Some(candidate) => {
      assert_true(candidate.commands.length() > 0)
      assert_true(brotli_commands_copy_bytes(candidate.commands) > 0)
      let body = brotli_write_best_lz77_metablock(
        input,
        candidate.commands,
        true,
        10,
        true,
        0,
        0,
      )
      let encoded = BrotliBitWriter::new(16 + body.buf.length())
      brotli_encode_window_bits(encoded, 22)
      encoded.write_from_bits(body.buf, body.bit_pos)
      let decoded = @decode.unbrotli_sync(encoded.finish())
      assert_eq(decoded.length(), input.length())
      for i in 0..<decoded.length() {
        assert_eq(decoded[i], input[i])
      }
    }
    None => fail("expected bounded shortest-path candidate")
  }
  let encoded = brotli_sync(input, opts={
    quality: 10,
    window_bits: 22,
    max_input_size: default_max_input_size,
  })
  let decoded = @decode.unbrotli_sync(encoded)
  assert_eq(decoded.length(), input.length())
  for i in 0..<decoded.length() {
    assert_eq(decoded[i], input[i])
  }
}

///|
test "brotli_sync q10 bounded shortest-path enumerates multiple matches" {
  let input : FixedArray[Byte] = [
    b'a', b'b', b'c', b'd', b'e', b'f', b'X', b'a', b'b', b'c', b'd', b'e', b'f',
    b'Y', b'a', b'b', b'c', b'd', b'e', b'f', b'Z',
  ]
  let config = brotli_bounded_shortest_path_config(
    brotli_four_byte_hash_config(
      brotli_high_quality_hash_config_for_quality(10),
    ),
  )
  let previous = brotli_previous_match_positions(input, config)
  let distance_cache : FixedArray[Int32] = [4, 11, 15, 16]
  let lengths : Array[Int32] = []
  let distances : Array[Int32] = []
  brotli_bounded_previous_hash_matches_flat(
    input, previous, 14, config, distance_cache, lengths, distances,
  )
  let mut saw_distance_7 = false
  let mut saw_distance_14 = false
  for i in 0..<lengths.length() {
    if distances[i] == 7 && lengths[i] >= 6 {
      saw_distance_7 = true
    }
    if distances[i] == 14 && lengths[i] >= 6 {
      saw_distance_14 = true
    }
  }
  assert_true(saw_distance_7)
  assert_true(saw_distance_14)
}

///|
test "brotli_sync q10 bounded suffix tree enumerates matches" {
  let input : FixedArray[Byte] = [
    b'a', b'b', b'c', b'd', b'e', b'f', b'X', b'a', b'b', b'c', b'd', b'e', b'f',
    b'Y', b'a', b'b', b'c', b'd', b'e', b'f', b'Z',
  ]
  let config = brotli_bounded_shortest_path_config(
    brotli_four_byte_hash_config(
      brotli_high_quality_hash_config_for_quality(10),
    ),
  )
  let table = brotli_bounded_suffix_tree_match_table(input, config)
  let mut saw_distance_7 = false
  let mut saw_distance_14 = false
  for i in table.offsets[14]..<table.offsets[15] {
    if table.distances[i] == 7 && table.lengths[i] >= 6 {
      saw_distance_7 = true
    }
    if table.distances[i] == 14 && table.lengths[i] >= 6 {
      saw_distance_14 = true
    }
  }
  assert_true(saw_distance_7)
  assert_true(saw_distance_14)
}

///|
test "brotli_sync q10 bounded shortest-path costs recent distances" {
  let cached : FixedArray[Int32] = [4, 11, 15, 16]
  let uncached : FixedArray[Int32] = [11, 15, 16, 20]
  let model = brotli_bounded_shortest_path_default_cost_model()
  assert_true(
    brotli_bounded_shortest_path_copy_cost(8, 4, 64, cached, model) <
    brotli_bounded_shortest_path_copy_cost(8, 4, 64, uncached, model),
  )
  assert_eq(brotli_compute_distance_code(4, 64, cached), 0)
  assert_true(brotli_compute_distance_code(4, 64, uncached) >= 16)
}

///|
test "brotli_sync q10 bounded shortest-path cost model follows histograms" {
  let input : FixedArray[Byte] = [
    b'a', b'a', b'a', b'a', b'b', b'c', b'd', b'e', b'f', b'g', b'h', b'i',
  ]
  let commands : Array[BrotliEncodeCommand] = []
  commands.push(brotli_make_encode_command(0, input.length(), 0, 0, false))
  let model = brotli_bounded_shortest_path_cost_model_from_commands(
    input, commands,
  )
  assert_true(
    model.literal_bits[b'a'.to_int()] <= model.literal_bits[b'i'.to_int()],
  )
}

///|
test "brotli bounded shortest-path offer_state keeps the single best beam state" {
  let state_count = 4
  let costs = FixedArray::make(state_count, 9999)
  let cache0 = FixedArray::make(state_count, 0)
  let cache1 = FixedArray::make(state_count, 0)
  let cache2 = FixedArray::make(state_count, 0)
  let cache3 = FixedArray::make(state_count, 0)
  let previous_position = FixedArray::make(state_count, -1)
  let previous_slot = FixedArray::make(state_count, -1)
  let copy_length = FixedArray::make(state_count, 0)
  let copy_distance = FixedArray::make(state_count, 0)
  let copy_output_length = FixedArray::make(state_count, 0)
  brotli_bounded_shortest_path_offer_state(
    costs,
    cache0,
    cache1,
    cache2,
    cache3,
    previous_position,
    previous_slot,
    copy_length,
    copy_distance,
    copy_output_length,
    1,
    30,
    [4, 11, 15, 16],
    0,
    0,
    4,
    4,
    0,
  )
  brotli_bounded_shortest_path_offer_state(
    costs,
    cache0,
    cache1,
    cache2,
    cache3,
    previous_position,
    previous_slot,
    copy_length,
    copy_distance,
    copy_output_length,
    1,
    10,
    [7, 11, 15, 16],
    0,
    1,
    5,
    7,
    0,
  )
  brotli_bounded_shortest_path_offer_state(
    costs,
    cache0,
    cache1,
    cache2,
    cache3,
    previous_position,
    previous_slot,
    copy_length,
    copy_distance,
    copy_output_length,
    1,
    20,
    [9, 11, 15, 16],
    0,
    0,
    6,
    9,
    0,
  )
  // beam_width is 1: offer_state keeps only the single cheapest state per
  // position. Offering costs 30, then 10, then 20 must leave the slot holding
  // the best (cost 10) candidate and its associated cache/back-pointers.
  let first = brotli_bounded_shortest_path_state_index(1, 0)
  assert_eq(costs[first], 10)
  assert_eq(cache0[first], 7)
  assert_eq(previous_slot[first], 1)
  assert_eq(copy_length[first], 5)
  assert_eq(copy_distance[first], 7)
}

///|
test "brotli_sync q2 through q9 allow two-mebibyte chunks" {
  assert_eq(brotli_standard_chunk_size_for_quality(2), 2097152)
  assert_eq(brotli_standard_chunk_size_for_quality(8), 2097152)
  assert_eq(brotli_standard_chunk_size_for_quality(9), 2097152)
  assert_eq(brotli_standard_chunk_size_for_quality(10), 1048576)
  assert_eq(
    brotli_hash_max_input_length(brotli_natural_hash_config_for_quality(2)),
    2097152,
  )
  assert_eq(
    brotli_effective_max_commands(
      brotli_natural_hash_config_for_quality(2),
      65536,
    ),
    52000,
  )
  assert_eq(
    brotli_effective_max_commands(
      brotli_natural_hash_config_for_quality(2),
      2097152,
    ),
    104000,
  )
  assert_eq(
    brotli_hash_max_input_length(brotli_natural_hash_config_for_quality(8)),
    2097152,
  )
  assert_eq(
    brotli_hash_max_input_length(brotli_intermediate_hash_config_for_quality(8)),
    2097152,
  )
  assert_eq(
    brotli_hash_max_input_length(brotli_high_quality_hash_config_for_quality(9)),
    2097152,
  )
}

///|
test "brotli_sync encoder uses distance-cache short codes" {
  let distance_cache : FixedArray[Int32] = [4, 11, 15, 16]
  inspect(brotli_compute_distance_code(4, 64, distance_cache), content="0")
  inspect(brotli_compute_distance_code(11, 64, distance_cache), content="1")
  inspect(brotli_compute_distance_code(15, 64, distance_cache), content="2")
  inspect(brotli_compute_distance_code(16, 64, distance_cache), content="3")
  let same_distance = brotli_make_encode_command_with_distance_code(
    0, 4, 8, 4, 0,
  )
  assert_false(brotli_command_uses_distance_symbol(same_distance))
  let cached_distance = brotli_make_encode_command_with_distance_code(
    4, 3, 8, 11, 1,
  )
  assert_true(brotli_command_uses_distance_symbol(cached_distance))
  assert_eq(cached_distance.distance_prefix.symbol, 1)
  brotli_update_distance_cache(distance_cache, 11, 1)
  inspect(distance_cache[0], content="11")
  inspect(distance_cache[1], content="4")
  let carried_cache : FixedArray[Int32] = [8, 4, 11, 15]
  let repeated : FixedArray[Byte] = [
    b'a', b'b', b'c', b'd', b'a', b'b', b'c', b'd', b'a', b'b', b'c', b'd',
  ]
  match
    brotli_build_simple_lz77_command_candidate(
      repeated,
      brotli_hash_config_for_quality(5),
      carried_cache,
    ) {
    Some(candidate) => {
      assert_true(candidate.commands.length() > 0)
      assert_true(brotli_command_uses_distance_symbol(candidate.commands[0]))
      assert_eq(candidate.commands[0].distance_prefix.symbol, 1)
      inspect(candidate.distance_cache[0], content="4")
      inspect(candidate.distance_cache[1], content="8")
    }
    None => fail("expected carried distance-cache command")
  }
}

///|
fn brotli_reference_command_prefix_for_mode(
  insert_length : Int32,
  copy_length : Int32,
  mode : Int32,
) -> BrotliCommandPrefix raise FbrError {
  for symbol in 0..<@brotli.brotli_num_command_symbols {
    let info = @brotli.brotli_build_command_info(symbol)
    let distance_ok = if mode == 2 {
      true
    } else if mode == 1 {
      info.distance_code < 0
    } else {
      info.distance_code >= 0
    }
    if distance_ok &&
      insert_length >= info.insert_len_offset &&
      copy_length >= info.copy_len_offset {
      let insert_extra = insert_length - info.insert_len_offset
      let copy_extra = copy_length - info.copy_len_offset
      if insert_extra < 1 << info.insert_len_extra_bits &&
        copy_extra < 1 << info.copy_len_extra_bits {
        return {
          symbol,
          insert_extra,
          copy_extra,
          insert_extra_bits: info.insert_len_extra_bits,
          copy_extra_bits: info.copy_len_extra_bits,
        }
      }
    }
  }
  raise @common.fbr_err(
    BrotliInvalidMetablock,
    msg="no reference command prefix",
  )
}

///|
fn assert_command_prefix_matches_reference(
  insert_length : Int32,
  copy_length : Int32,
  mode : Int32,
) -> Unit raise {
  let direct_result = capture_fbr_success(() => {
    brotli_command_prefix_for_mode(insert_length, copy_length, mode)
  })
  let reference_result = capture_fbr_success(() => {
    brotli_reference_command_prefix_for_mode(insert_length, copy_length, mode)
  })
  match (direct_result, reference_result) {
    (Some(direct), Some(reference)) => {
      assert_eq(direct.symbol, reference.symbol)
      assert_eq(direct.insert_extra, reference.insert_extra)
      assert_eq(direct.copy_extra, reference.copy_extra)
      assert_eq(direct.insert_extra_bits, reference.insert_extra_bits)
      assert_eq(direct.copy_extra_bits, reference.copy_extra_bits)
    }
    (None, None) => ()
    _ => fail("command prefix lookup diverged from reference scan")
  }
}

///|
test "brotli encoder command prefix table matches reference scan" {
  for insert_code in 0..<@brotli.brotli_insert_length_extra_bits.length() {
    let insert_offset = @brotli.brotli_prefix_offset(
      @brotli.brotli_insert_length_extra_bits, insert_code, 0,
    )
    let insert_last = insert_offset +
      (1 << @brotli.brotli_insert_length_extra_bits[insert_code]) -
      1
    for copy_code in 0..<@brotli.brotli_copy_length_extra_bits.length() {
      let copy_offset = @brotli.brotli_prefix_offset(
        @brotli.brotli_copy_length_extra_bits, copy_code, 2,
      )
      let copy_last = copy_offset +
        (1 << @brotli.brotli_copy_length_extra_bits[copy_code]) -
        1
      for mode in 0..<=2 {
        assert_command_prefix_matches_reference(
          insert_offset, copy_offset, mode,
        )
        assert_command_prefix_matches_reference(insert_offset, copy_last, mode)
        assert_command_prefix_matches_reference(insert_last, copy_offset, mode)
        assert_command_prefix_matches_reference(insert_last, copy_last, mode)
      }
    }
  }
}

///|
test "brotli encoder maps distance prefixes by range boundary" {
  for
    code in @brotli.brotli_num_distance_short_codes..<@brotli.brotli_distance_alphabet_size(
      0, 0, 24,
    ) {
    let extra_bits = @brotli.brotli_distance_extra_bits(code, 0, 0)
    let offset = @brotli.brotli_distance_offset(code, 0, 0)
    let first = brotli_distance_prefix_for_distance(offset)
    assert_eq(first.symbol, code)
    assert_eq(first.insert_extra_bits, extra_bits)
    assert_eq(first.insert_extra, 0)
    let last_extra = (1 << extra_bits) - 1
    let last = brotli_distance_prefix_for_distance(offset + last_extra)
    assert_eq(last.symbol, code)
    assert_eq(last.insert_extra_bits, extra_bits)
    assert_eq(last.insert_extra, last_extra)
  }
}

///|
test "brotli_sync matcher probes distance-cache candidates" {
  let input : FixedArray[Byte] = [
    b'a', b'b', b'c', b'd', b'0', b'1', b'a', b'b', b'c', b'd', b'2', b'3',
  ]
  let config = brotli_high_quality_hash_config_for_quality(9)
  let previous = brotli_previous_match_positions(input, config)
  let distance_cache : FixedArray[Int32] = [6, 11, 15, 16]
  let (length, distance) = brotli_longest_previous_hash_match_with_cache(
    input, previous, 6, config, distance_cache,
  )
  inspect(length, content="4")
  inspect(distance, content="6")
}

///|
/// The hash-chain walk uses a boundary-byte pre-check that skips any candidate
/// whose byte at offset `best_length` differs, since its common prefix cannot
/// then exceed the incumbent. This must never discard a genuinely longer match
/// that sits deeper in the chain than a shorter one. Here the most recent chain
/// entry (distance 12) matches only the 4-byte prefix while the older entry
/// (distance 32) matches all 16 bytes; the walk sets best_length=4 on the short
/// one first, so the long one is reached only after the pre-check, which must
/// pass it through. A regression that wrongly skipped it would return (4, 12).
test "brotli matcher keeps longer chain match past boundary pre-check" {
  let input : FixedArray[Byte] = [
    // [0..15] long source
    b'A', b'B', b'C', b'D', b'E', b'F', b'G', b'H', b'I', b'J', b'K', b'L', b'M',
    b'N', b'O', b'P',
    // [16..19] filler (distinct hash)
     b'1', b'2', b'3', b'4',
    // [20..27] short source: ABCD prefix then diverges
     b'A', b'B', b'C', b'D', b'w', b'x', b'y', b'z',
    // [28..31] filler
     b'5', b'6', b'7', b'8',
    // [32..47] match target, identical to [0..15]
     b'A', b'B', b'C', b'D', b'E', b'F', b'G', b'H', b'I', b'J', b'K', b'L', b'M',
    b'N', b'O', b'P',
  ]
  let config = brotli_high_quality_hash_config_for_quality(9)
  let previous = brotli_previous_match_positions(input, config)
  // All cache distances exceed the position, so no distance-cache candidate
  // qualifies; the result is determined purely by the hash chain.
  let distance_cache : FixedArray[Int32] = [100, 100, 100, 100]
  let (length, distance) = brotli_longest_previous_hash_match_with_cache(
    input, previous, 32, config, distance_cache,
  )
  inspect(length, content="16")
  inspect(distance, content="32")
}

///|
test "brotli_sync q2 keeps alternate hash candidates exact-costed" {
  let input = FixedArray::make(1400, b'\x00')
  let alphabet : FixedArray[Byte] = [b'A', b'B', b'C', b'D']
  let mut state = 17
  for chunk in 0..<200 {
    let offset = chunk * 7
    input[offset] = b'A'
    input[offset + 1] = b'B'
    input[offset + 2] = b'C'
    input[offset + 3] = b'A'
    input[offset + 4] = b'B'
    input[offset + 5] = b'C'
    input[offset + 6] = alphabet[state % 4]
    state = (state * 73 + 41) % 257
  }
  let natural = brotli_natural_hash_config_for_quality(2)
  let four_byte = brotli_four_byte_hash_config(natural)
  inspect(natural.hash_bytes, content="3")
  inspect(natural.table_size, content="32768")
  inspect(natural.max_match_checks, content="8")
  inspect(natural.min_match_length, content="10")
  inspect(natural.max_commands, content="52000")
  inspect(four_byte.hash_bytes, content="4")
  inspect(four_byte.table_size, content="32768")
  inspect(
    brotli_high_quality_hash_config_for_quality(9).table_size,
    content="32768",
  )
  inspect(
    brotli_high_quality_hash_config_for_quality(9).max_match_checks,
    content="32",
  )
  inspect(
    brotli_high_quality_hash_config_for_quality(9).min_match_length,
    content="5",
  )
  inspect(
    brotli_high_quality_hash_config_for_quality(9).max_commands,
    content="300000",
  )
  inspect(
    brotli_intermediate_hash_config_for_quality(4).max_match_checks,
    content="8",
  )
  inspect(
    brotli_intermediate_hash_config_for_quality(4).min_match_length,
    content="6",
  )
  inspect(
    brotli_intermediate_hash_config_for_quality(6).max_match_checks,
    content="16",
  )
  inspect(
    brotli_intermediate_hash_config_for_quality(8).max_match_checks,
    content="32",
  )
  inspect(
    brotli_intermediate_hash_config_for_quality(8).max_commands,
    content="240000",
  )
  inspect(brotli_hash_config_for_quality(4).lazy_lookahead, content="0")
  inspect(brotli_natural_hash_config_for_quality(8).lazy_lookahead, content="0")
  inspect(
    brotli_intermediate_hash_config_for_quality(8).lazy_lookahead,
    content="0",
  )
  inspect(
    brotli_high_quality_hash_config_for_quality(9).lazy_lookahead,
    content="3",
  )
  assert_true(brotli_use_intermediate_lz77_candidate(3))
  assert_true(brotli_use_intermediate_lz77_candidate(4))
  assert_true(brotli_use_intermediate_lz77_candidate(5))
  assert_true(brotli_use_intermediate_lz77_candidate(6))
  assert_true(brotli_use_intermediate_lz77_candidate(7))
  assert_true(brotli_use_intermediate_lz77_candidate(8))
  assert_true(brotli_use_intermediate_lz77_candidate(9))
  assert_true(brotli_use_intermediate_four_byte_candidate(4, 65536))
  assert_true(brotli_use_intermediate_four_byte_candidate(5, 65536))
  assert_false(brotli_use_intermediate_four_byte_candidate(6, 65536))
  assert_true(brotli_use_intermediate_four_byte_candidate(6, 65537))
  assert_false(brotli_use_intermediate_four_byte_candidate(7, 65536))
  assert_true(brotli_use_intermediate_four_byte_candidate(7, 65537))
  assert_true(brotli_use_intermediate_four_byte_candidate(8, 65536))
  assert_false(brotli_use_natural_four_byte_candidate(3, 65536))
  assert_false(brotli_use_natural_four_byte_candidate(4, 65536))
  assert_false(brotli_use_natural_four_byte_candidate(5, 65536))
  assert_false(brotli_use_natural_four_byte_candidate(6, 65536))
  assert_false(brotli_use_natural_four_byte_candidate(8, 65536))
  assert_true(brotli_use_natural_four_byte_candidate(9, 65536))
  assert_false(brotli_use_context16_first_low_quality_candidate(1, 8192))
  assert_true(brotli_use_context16_first_low_quality_candidate(1, 524288))
  assert_false(brotli_use_context16_first_low_quality_candidate(2, 4096))
  assert_true(brotli_use_context16_first_low_quality_candidate(2, 8192))
  assert_false(brotli_use_literal_split_lz77_candidate(3))
  assert_false(brotli_use_literal_split_lz77_candidate(4))
  assert_false(brotli_use_literal_split_lz77_candidate(8))
  assert_true(brotli_use_literal_split_lz77_candidate(9))
  assert_false(brotli_use_context8_first_lz77_candidate(3, 4096))
  assert_true(brotli_use_context8_first_lz77_candidate(3, 8192))
  assert_false(brotli_use_context8_first_lz77_candidate(4, 4096))
  assert_true(brotli_use_context8_first_lz77_candidate(4, 8192))
  assert_true(brotli_use_context8_first_lz77_candidate(8, 65536))
  assert_true(brotli_use_context8_first_lz77_candidate(9, 65536))
  assert_true(brotli_use_context8_first_lz77_candidate(10, 65536))
  assert_true(brotli_use_context8_first_lz77_candidate(11, 65536))
  assert_true(brotli_use_literal_only_lz77_candidate(3, 4096))
  assert_false(brotli_use_literal_only_lz77_candidate(3, 8192))
  assert_true(brotli_use_literal_only_lz77_candidate(4, 4096))
  assert_false(brotli_use_literal_only_lz77_candidate(4, 8192))
  assert_false(brotli_use_literal_only_lz77_candidate(8, 65536))
  assert_false(brotli_use_literal_only_lz77_candidate(9, 65536))
  assert_false(brotli_use_literal_only_lz77_candidate(10, 65536))
  assert_false(brotli_use_literal_only_lz77_candidate(11, 65536))
  inspect(
    brotli_high_quality_hash_config_for_quality(10).max_match_checks,
    content="256",
  )
  inspect(
    brotli_high_quality_hash_config_for_quality(10).min_match_length,
    content="5",
  )
  inspect(
    brotli_high_quality_hash_config_for_quality(10).max_commands,
    content="600000",
  )
  inspect(
    brotli_high_quality_hash_config_for_quality(10).table_size,
    content="131072",
  )
  inspect(
    brotli_high_quality_hash_config_for_quality(11).max_match_checks,
    content="256",
  )
  inspect(
    brotli_high_quality_hash_config_for_quality(11).max_commands,
    content="600000",
  )
  inspect(
    brotli_high_quality_hash_config_for_quality(11).table_size,
    content="131072",
  )
  assert_false(brotli_use_context4_lz77_candidate(3))
  assert_false(brotli_use_context4_lz77_candidate(4))
  assert_false(brotli_use_context4_lz77_candidate(8))
  assert_true(brotli_use_context4_lz77_candidate(9))
  assert_false(brotli_use_context16_lz77_candidate(3))
  assert_false(brotli_use_context16_lz77_candidate(4))
  assert_false(brotli_use_context16_lz77_candidate(8))
  assert_true(brotli_use_context16_lz77_candidate(9))
  assert_false(brotli_use_command_distance_split_lz77_candidates(3))
  assert_false(brotli_use_command_distance_split_lz77_candidates(4))
  assert_false(brotli_use_command_distance_split_lz77_candidates(8))
  assert_true(brotli_use_command_distance_split_lz77_candidates(9))
  let best3 = match brotli_build_simple_lz77_commands(input, natural) {
    Some(commands) =>
      brotli_write_best_lz77_metablock(input, commands, true, 2, true, 0, 0)
    None => fail("expected three-byte hash candidate")
  }
  let previous = brotli_previous_match_positions(input, natural)
  let cache_a : FixedArray[Int32] = [4, 11, 15, 16]
  let cache_b : FixedArray[Int32] = [4, 11, 15, 16]
  let commands_a = match
    brotli_build_simple_lz77_commands_with_distance_cache(
      input, natural, cache_a,
    ) {
    Some(commands) => commands
    None => fail("expected normal LZ77 commands")
  }
  let commands_b = match
    brotli_build_simple_lz77_commands_with_distance_cache_and_previous(
      input, natural, cache_b, previous,
    ) {
    Some(commands) => commands
    None => fail("expected previous-table LZ77 commands")
  }
  assert_eq(commands_a.length(), commands_b.length())
  assert_eq(cache_a[0], cache_b[0])
  assert_eq(cache_a[1], cache_b[1])
  assert_eq(cache_a[2], cache_b[2])
  assert_eq(cache_a[3], cache_b[3])
  for i in 0..<commands_a.length() {
    assert_eq(commands_a[i].insert_start, commands_b[i].insert_start)
    assert_eq(commands_a[i].insert_length, commands_b[i].insert_length)
    assert_eq(commands_a[i].copy_length, commands_b[i].copy_length)
    assert_eq(commands_a[i].output_length, commands_b[i].output_length)
    assert_eq(commands_a[i].has_copy, commands_b[i].has_copy)
    assert_eq(commands_a[i].command.symbol, commands_b[i].command.symbol)
    assert_eq(
      commands_a[i].command.insert_extra,
      commands_b[i].command.insert_extra,
    )
    assert_eq(
      commands_a[i].command.copy_extra,
      commands_b[i].command.copy_extra,
    )
    assert_eq(
      commands_a[i].distance_prefix.symbol,
      commands_b[i].distance_prefix.symbol,
    )
    assert_eq(
      commands_a[i].distance_prefix.insert_extra,
      commands_b[i].distance_prefix.insert_extra,
    )
  }
  let best4 = match brotli_build_simple_lz77_commands(input, four_byte) {
    Some(commands) =>
      brotli_write_best_lz77_metablock(input, commands, true, 2, true, 0, 0)
    None => fail("expected four-byte hash candidate")
  }
  assert_true(best3.bit_pos > 0)
  assert_true(best4.bit_pos > 0)
  let q2 = brotli_sync(input, opts={
    quality: 2,
    window_bits: 22,
    max_input_size: default_max_input_size,
  })
  assert_true(q2.length() <= 195)
  let decoded = @decode.unbrotli_sync(q2)
  assert_eq(decoded.length(), input.length())
  for i in 0..<decoded.length() {
    assert_eq(decoded[i], input[i])
  }
}

///|
test "brotli_sync q2 uses identity static dictionary words" {
  let input = str_to_u8(
    "time area unit home work water world house about other these first right after where",
  )
  let config = brotli_hash_config_for_quality(2)
  match brotli_build_identity_dictionary_commands(input, config, 0, 22) {
    Some(commands) => {
      assert_true(commands.length() > 8)
      assert_eq(commands[0].insert_length, 0)
      assert_eq(commands[0].copy_length, 4)
      assert_true(commands[0].has_copy)
    }
    None => fail("expected static dictionary command candidate")
  }
  let stored = brotli_stored_baseline(input)
  let q2 = brotli_sync(input, opts={
    quality: 2,
    window_bits: 22,
    max_input_size: default_max_input_size,
  })
  assert_true(q2.length() < stored.length())
  let decoded = @decode.unbrotli_sync(q2)
  assert_eq(decoded.length(), input.length())
  for i in 0..<decoded.length() {
    assert_eq(decoded[i], input[i])
  }
}

///|
test "brotli_sync q2 uses uppercase static dictionary transforms" {
  let input = str_to_u8("Time Area Unit Home Work")
  let config = brotli_hash_config_for_quality(2)
  let index = brotli_build_dictionary_encode_index()
  let mut found_transform = false
  for position in 0..<input.length() {
    match brotli_find_identity_dictionary_match(index, input, position, 0, 22) {
      Some((length, _, distance)) => {
        let identity_limit = 1 +
          (1 << brotli_dictionary_size_bits_by_length[length])
        if distance > identity_limit {
          found_transform = true
        }
      }
      None => ()
    }
  }
  assert_true(found_transform)
  match brotli_build_identity_dictionary_commands(input, config, 0, 22) {
    Some(commands) => {
      assert_true(commands.length() >= 5)
      assert_eq(commands[0].insert_length, 0)
      assert_eq(commands[0].copy_length, 4)
      assert_true(commands[0].has_copy)
    }
    None => fail("expected transformed static dictionary command candidate")
  }
  let encoded = brotli_sync(input, opts={
    quality: 2,
    window_bits: 22,
    max_input_size: default_max_input_size,
  })
  let decoded = @decode.unbrotli_sync(encoded)
  assert_eq(decoded.length(), input.length())
  for i in 0..<decoded.length() {
    assert_eq(decoded[i], input[i])
  }
}

///|
test "brotli_sync q2 uses static dictionary suffix transforms" {
  let input = str_to_u8("time area unit ")
  let config = brotli_hash_config_for_quality(2)
  let index = brotli_build_dictionary_encode_index()
  match brotli_find_identity_dictionary_match(index, input, 0, 0, 22) {
    Some((word_length, output_length, distance)) => {
      assert_eq(word_length, 4)
      assert_eq(output_length, 5)
      let identity_limit = 1 +
        (1 << brotli_dictionary_size_bits_by_length[word_length])
      assert_true(distance >= identity_limit)
    }
    None => fail("expected suffix static dictionary match")
  }
  match brotli_build_identity_dictionary_commands(input, config, 0, 22) {
    Some(commands) => {
      assert_true(commands.length() >= 3)
      assert_eq(commands[0].insert_length, 0)
      assert_eq(commands[0].copy_length, 4)
      assert_true(commands[0].has_copy)
    }
    None => fail("expected suffix static dictionary command candidate")
  }
  let encoded = brotli_sync(input, opts={
    quality: 2,
    window_bits: 22,
    max_input_size: default_max_input_size,
  })
  let decoded = @decode.unbrotli_sync(encoded)
  assert_eq(decoded.length(), input.length())
  for i in 0..<decoded.length() {
    assert_eq(decoded[i], input[i])
  }
}

///|
test "brotli_sync q2 compresses chunked large input" {
  let input = FixedArray::make(200_000, b'\x00')
  let pattern : FixedArray[Byte] = [b'A', b'B', b'C', b'D', b'E']
  for i in 0..<input.length() {
    input[i] = pattern[i % pattern.length()]
  }
  let stored = brotli_stored_baseline(input)
  let q2 = brotli_sync(input, opts={
    quality: 2,
    window_bits: 22,
    max_input_size: default_max_input_size,
  })
  assert_true(q2.length() < stored.length())
  let decoded = @decode.unbrotli_sync(q2)
  assert_eq(decoded.length(), input.length())
  for i in 0..<decoded.length() {
    assert_eq(decoded[i], input[i])
  }
}

///|
test "brotli_sync q2 compresses high alphabet repetitive chunks" {
  let input = FixedArray::make(80_000, b'\x00')
  for i in 0..<input.length() {
    input[i] = (i & 0xff).to_byte()
  }
  assert_true(brotli_count_unique_literals_up_to(input, 16) > 16)
  let stored = brotli_stored_baseline(input)
  let q2 = brotli_sync(input, opts={
    quality: 2,
    window_bits: 22,
    max_input_size: default_max_input_size,
  })
  assert_true(q2.length() < stored.length())
  let decoded = @decode.unbrotli_sync(q2)
  assert_eq(decoded.length(), input.length())
  for i in 0..<decoded.length() {
    assert_eq(decoded[i], input[i])
  }
}

///|
test "brotli_sync q9 mixed dictionary beats q8 on dictionary text" {
  // English words from the static dictionary, repeated to give the mixed
  // dictionary candidate enough input to engage (>= 8192 bytes).
  let words = str_to_u8(
    " the time was full of work because they could find new other place over",
  )
  let pattern = words
  let total = 9000
  let input = FixedArray::make(total, b'\x00')
  let pattern_len = pattern.length()
  for i in 0..<total {
    input[i] = pattern[i % pattern_len]
  }
  let q8 = brotli_sync(input, opts={
    quality: 8,
    window_bits: 22,
    max_input_size: default_max_input_size,
  })
  let q9 = brotli_sync(input, opts={
    quality: 9,
    window_bits: 22,
    max_input_size: default_max_input_size,
  })
  // q9 enables the mixed-dictionary candidate, so the output is not larger
  // than q8 for any input we can reach this gate with.
  assert_true(q9.length() <= q8.length())
  let decoded_q9 = @decode.unbrotli_sync(q9)
  assert_eq(decoded_q9.length(), input.length())
  for i in 0..<decoded_q9.length() {
    assert_eq(decoded_q9[i], input[i])
  }
}

///|
test "brotli_sync q0 through q11 round-trip" {
  let input : FixedArray[Byte] = [0, 1, 1, 2, 3, 5, 8, 13]
  for quality in 0..<=11 {
    let compressed = brotli_sync(input, opts={
      quality,
      window_bits: 22,
      max_input_size: default_max_input_size,
    })
    let decoded = @decode.unbrotli_sync(compressed)
    assert_eq(decoded.length(), input.length())
    for i in 0..<input.length() {
      assert_eq(decoded[i], input[i])
    }
  }
}

///|
test "brotli_sync default quality round-trips" {
  let input : FixedArray[Byte] = [9, 8, 7]
  let compressed = brotli_sync(input)
  let decoded = @decode.unbrotli_sync(compressed)
  assert_eq(decoded.length(), input.length())
  for i in 0..<input.length() {
    assert_eq(decoded[i], input[i])
  }
}

///|
test "brotli_sync rejects invalid quality" {
  let input : FixedArray[Byte] = [1]
  assert_brotli_error(
    () => {
      brotli_sync(input, opts={
        quality: 12,
        window_bits: 22,
        max_input_size: default_max_input_size,
      })
    },
    InvalidZipData,
  )
}

///|
test "brotli_sync enforces max_input_size" {
  let input : FixedArray[Byte] = [1, 2]
  assert_brotli_error(
    () => {
      brotli_sync(input, opts={
        quality: 1,
        window_bits: 22,
        max_input_size: 1,
      })
    },
    InvalidZipData,
  )
}

///|
fn assert_roundtrip_bytes(
  input : FixedArray[Byte],
  compressed : FixedArray[Byte],
) -> Unit raise {
  let decoded = @decode.unbrotli_sync(compressed)
  assert_eq(decoded.length(), input.length())
  for i in 0..<input.length() {
    assert_eq(decoded[i], input[i])
  }
}

///|
fn make_periodic_chunk(length : Int32) -> FixedArray[Byte] {
  let input = FixedArray::make(length, b'\x00')
  let pattern : FixedArray[Byte] = [
    b'm', b'o', b'o', b'n', b'b', b'i', b't', b'-', b'b', b'r', b'o', b't', b'l',
    b'i', b'-', b'c', b'h', b'u', b'n', b'k',
  ]
  for i in 0..<length {
    input[i] = pattern[i % pattern.length()]
  }
  input
}

///|
test "brotli_encode_chunked_standard round-trips compressed and stored chunks" {
  let compressible = make_periodic_chunk(70_000)
  let compressed = brotli_encode_chunked_standard(compressible, {
    quality: 4,
    window_bits: 22,
    max_input_size: default_max_input_size,
  })
  assert_roundtrip_bytes(compressible, compressed)

  let noisy = FixedArray::make(70_000, b'\x00')
  let mut state = 0x1234_5678
  for i in 0..<noisy.length() {
    state = state * 1103515245 + 12345
    noisy[i] = ((state >> 16) & 0xff).to_byte()
  }
  let stored = brotli_encode_chunked_standard(noisy, {
    quality: 4,
    window_bits: 22,
    max_input_size: default_max_input_size,
  })
  assert_roundtrip_bytes(noisy, stored)
}

///|
test "mixed dictionary LZ77 candidate preserves dictionary and normal copies" {
  let words = str_to_u8(
    " the time was full of work because they could find new other place over",
  )
  let input = FixedArray::make(12_000, b'\x00')
  for i in 0..<input.length() {
    input[i] = words[i % words.length()]
  }
  let config = brotli_four_byte_hash_config(
    brotli_high_quality_hash_config_for_quality(10),
  )
  let commands = match
    brotli_build_mixed_dictionary_lz77_commands(input, config, 0, 22) {
    Some(commands) => commands
    None => fail("expected mixed dictionary/LZ77 commands")
  }
  let mut copy_bytes = 0
  for i in 0..<commands.length() {
    if commands[i].has_copy {
      copy_bytes += commands[i].output_length
    }
  }
  assert_true(copy_bytes > input.length() / 2)

  let body = brotli_write_best_lz77_metablock(
    input, commands, true, 10, true, 0, 0,
  )
  let encoded = BrotliBitWriter::new(16 + body.buf.length())
  brotli_encode_window_bits(encoded, 22)
  encoded.write_from_bits(body.buf, body.bit_pos)
  assert_roundtrip_bytes(input, encoded.finish())
}

///|
test "small standard chunk tries literal-only candidate and round-trips" {
  let input = FixedArray::make(4096, b'\x00')
  let mut state = 12345
  for i in 0..<input.length() {
    state = (state * 73 + 41) % 9973
    input[i] = (32 + state % 95).to_byte()
  }
  let distance_cache : FixedArray[Int32] = [4, 11, 15, 16]
  let candidate = brotli_try_compressed_chunk(
    input,
    brotli_hash_config_for_quality(4),
    true,
    0,
    22,
    4,
    distance_cache,
    0,
    0,
  )
  guard candidate is Some(chunk) else {
    fail("expected literal-heavy chunk candidate")
  }
  let encoded = BrotliBitWriter::new(16 + chunk.writer.buf.length())
  brotli_encode_window_bits(encoded, 22)
  encoded.write_from_bits(chunk.writer.buf, chunk.writer.bit_pos)
  assert_roundtrip_bytes(input, encoded.finish())
}

///|
test "brotli_sync uses chunked standard path for large non-single-copy input" {
  let input = FixedArray::make(70_000, b'\x00')
  let mut state = 0x1234_5678
  for i in 0..<input.length() {
    state = state * 1103515245 + 12345
    input[i] = ((state >> 16) & 0xff).to_byte()
  }
  let compressed = brotli_sync(input, opts={
    quality: 4,
    window_bits: 22,
    max_input_size: default_max_input_size,
  })
  assert_roundtrip_bytes(input, compressed)
}

///|
test "brotli_sync q10 standard path handles dictionary-heavy text" {
  let words = str_to_u8(
    " the time was full of work because they could find new other place over",
  )
  let input = FixedArray::make(12_000, b'\x00')
  for i in 0..<input.length() {
    input[i] = words[i % words.length()]
  }
  let compressed = brotli_sync(input, opts={
    quality: 10,
    window_bits: 22,
    max_input_size: default_max_input_size,
  })
  assert_roundtrip_bytes(input, compressed)
}

///|
test "brotli_try_compressed_chunk exercises standard quality candidate matrix" {
  let input = make_periodic_chunk(12_000)
  let q2_cache : FixedArray[Int32] = [4, 11, 15, 16]
  let q2_candidate = brotli_try_compressed_chunk(
    input,
    brotli_hash_config_for_quality(2),
    true,
    0,
    22,
    2,
    q2_cache,
    0,
    0,
  )
  guard q2_candidate is Some(q2_chunk) else {
    fail("expected q2 compressed chunk candidate")
  }
  let q2_writer = BrotliBitWriter::new(16 + q2_chunk.writer.buf.length())
  brotli_encode_window_bits(q2_writer, 22)
  q2_writer.write_from_bits(q2_chunk.writer.buf, q2_chunk.writer.bit_pos)
  assert_roundtrip_bytes(input, q2_writer.finish())

  for quality in [4, 6, 8, 9, 10] {
    let distance_cache : FixedArray[Int32] = [4, 11, 15, 16]
    let candidate = brotli_try_compressed_chunk(
      input,
      brotli_hash_config_for_quality(quality),
      true,
      0,
      22,
      quality,
      distance_cache,
      b'k'.to_int(),
      b'n'.to_int(),
    )
    guard candidate is Some(chunk) else {
      fail("expected compressed chunk candidate")
    }
    let writer = BrotliBitWriter::new(16 + chunk.writer.buf.length())
    brotli_encode_window_bits(writer, 22)
    writer.write_from_bits(chunk.writer.buf, chunk.writer.bit_pos)
    assert_roundtrip_bytes(input, writer.finish())
  }
}

///|
test "brotli_try_compressed_chunk returns none for incompressible chunks" {
  let input = FixedArray::make(12_000, b'\x00')
  let mut state = 17
  for i in 0..<input.length() {
    state = state * 1664525 + 1013904223
    input[i] = ((state >> 16) & 0xff).to_byte()
  }
  let distance_cache : FixedArray[Int32] = [4, 11, 15, 16]
  let candidate = brotli_try_compressed_chunk(
    input,
    brotli_hash_config_for_quality(4),
    true,
    0,
    22,
    4,
    distance_cache,
    0,
    0,
  )
  guard candidate is None else {
    fail("expected no compressed chunk candidate")
  }
}

///|
test "brotli validation rejects negative max input size" {
  let input : FixedArray[Byte] = []
  assert_brotli_error(
    () => {
      brotli_sync(input, opts={
        quality: 1,
        window_bits: 22,
        max_input_size: -1,
      })
    },
    InvalidZipData,
  )
}

///|
test "encoder Huffman tree handles empty and length-limited histograms" {
  let empty = FixedArray::make(8, 0)
  let (empty_lengths, empty_max_bits) = h_tree(empty, 5)
  assert_eq(empty_lengths.length(), 0)
  assert_eq(empty_max_bits, 0)

  let skewed = FixedArray::make(20, 1)
  skewed[0] = 10_000
  let (lengths, max_bits) = h_tree(skewed, 5)
  assert_true(lengths.length() >= skewed.length())
  assert_true(max_bits <= 5)
  for i in 0..<lengths.length() {
    assert_true(lengths[i].to_int() <= 5)
  }
}

///|
test "hash configs preserve large chunk command budgets and density gates" {
  let natural = brotli_natural_hash_config_for_quality(4)
  assert_true(
    brotli_effective_max_commands(natural, 2_100_000) >
    brotli_effective_max_commands(natural, 1_000_000),
  )

  let dense = make_periodic_chunk(4096)
  assert_true(
    brotli_has_compressible_match_density(
      dense,
      brotli_hash_config_for_quality(4),
    ),
  )

  let sparse = FixedArray::make(4096, b'\x00')
  let mut state = 0x3456_789a
  for i in 0..<sparse.length() {
    state = state * 1664525 + 1013904223
    sparse[i] = ((state >> 16) & 0xff).to_byte()
  }
  assert_false(
    brotli_has_compressible_match_density(
      sparse,
      brotli_hash_config_for_quality(4),
    ),
  )
}

///|
test "hash match helpers cover four-byte and malformed previous-table paths" {
  let data : FixedArray[Byte] = [
    b'a', b'b', b'c', b'd', b'e', b'x', b'a', b'b', b'c', b'd', b'e', b'y',
  ]
  let config4 = brotli_four_byte_hash_config(
    brotli_high_quality_hash_config_for_quality(10),
  )
  assert_eq(brotli_match_hash(data, data.length() - 3, config4), 0)
  assert_true(brotli_match_hash(data, 0, config4) >= 0)

  let short_previous = brotli_previous_match_positions([b'a', b'b'], config4)
  assert_eq(short_previous.length(), 2)
  assert_eq(short_previous[0], -1)
  assert_eq(short_previous[1], -1)

  let previous4 = brotli_previous_match_positions(data, config4)
  assert_eq(previous4[6], 0)
  let lengths : Array[Int32] = []
  let distances : Array[Int32] = []
  brotli_bounded_previous_hash_matches_flat(
    data,
    previous4,
    6,
    brotli_bounded_shortest_path_config(config4),
    [4, 11, 15, 16],
    lengths,
    distances,
  )
  assert_true(lengths.length() > 0)
  assert_eq(distances[0], 6)

  let malformed_previous = FixedArray::make(1, -1)
  let no_lengths : Array[Int32] = []
  let no_distances : Array[Int32] = []
  brotli_bounded_previous_hash_matches_flat(
    data,
    malformed_previous,
    6,
    brotli_bounded_shortest_path_config(config4),
    [99, 100, 101, 102],
    no_lengths,
    no_distances,
  )
  assert_eq(no_lengths.length(), 0)
}

///|
test "bounded hash match recorder keeps the longest match per distance" {
  let lengths : Array[Int32] = []
  let distances : Array[Int32] = []
  brotli_record_flat_hash_match(lengths, distances, 0, 3, 4, 4)
  assert_eq(lengths.length(), 0)
  brotli_record_flat_hash_match(lengths, distances, 0, 4, 4, 4)
  brotli_record_flat_hash_match(lengths, distances, 0, 7, 4, 4)
  brotli_record_flat_hash_match(lengths, distances, 0, 5, 4, 4)
  assert_eq(lengths.length(), 1)
  assert_eq(lengths[0], 7)
  assert_eq(distances[0], 4)
}

///|
test "encoder command and block prefix helpers reject invalid lengths" {
  guard brotli_insert_prefix_code_for_length(-1) is None else {
    fail("expected invalid insert prefix")
  }
  guard brotli_copy_prefix_code_for_length(1) is None else {
    fail("expected invalid copy prefix")
  }
  let invalid_command = brotli_try_make_encode_command_with_distance_mode(
    0, -1, 0, 1, false, false,
  )
  guard invalid_command is None else {
    fail("expected invalid insert-only command")
  }

  assert_fbr_error(
    () => brotli_block_length_prefix(0),
    BrotliInvalidMetablock,
    "expected invalid block length",
  )
}

///|
test "literal-only command builder rejects inputs that should stay stored" {
  let empty : FixedArray[Byte] = []
  assert_false(brotli_literal_only_may_beat_stored(empty))
  guard brotli_build_literal_only_command(empty) is None else {
    fail("expected no literal-only command for empty input")
  }

  let too_large = FixedArray::make(65_537, b'a')
  guard brotli_build_literal_only_command(too_large) is None else {
    fail("expected no literal-only command past one meta-block")
  }

  let noisy = FixedArray::make(4096, b'\x00')
  for i in 0..<noisy.length() {
    noisy[i] = (i & 0xff).to_byte()
  }
  assert_false(brotli_literal_only_may_beat_stored(noisy))
}

///|
test "greedy distance cache probe schedule mirrors google quality tiers" {
  // q4..q6 probe the 4 plain cache entries, q7..q8 add the cache[0]+/-1..3
  // variants, and everything else keeps the caller's default. Mirrors
  // Google Brotli's `num_last_distances_to_check` for the H5/H6 hashers.
  for quality in 4..<=6 {
    assert_eq(brotli_greedy_distance_cache_codes_for_quality(quality, 16), 4)
  }
  for quality in 7..<=8 {
    assert_eq(brotli_greedy_distance_cache_codes_for_quality(quality, 16), 10)
  }
  assert_eq(brotli_greedy_distance_cache_codes_for_quality(3, 16), 16)
  assert_eq(brotli_greedy_distance_cache_codes_for_quality(9, 16), 16)
  assert_eq(brotli_greedy_distance_cache_codes_for_quality(11, 16), 16)

  // The scheduled probe budgets flow into every greedy parser config, and
  // q2 keeps its no-probe low-quality shape.
  assert_eq(brotli_hash_config_for_quality(5).max_distance_cache_codes, 4)
  assert_eq(
    brotli_natural_hash_config_for_quality(6).max_distance_cache_codes,
    4,
  )
  assert_eq(
    brotli_natural_hash_config_for_quality(2).max_distance_cache_codes,
    0,
  )
  assert_eq(
    brotli_intermediate_hash_config_for_quality(8).max_distance_cache_codes,
    10,
  )
  assert_eq(
    brotli_high_quality_hash_config_for_quality(9).max_distance_cache_codes,
    16,
  )
}

///|
test "dictionary index pool matches transform machinery and caches" {
  // The cached mixed index materializes each entry's transformed output
  // bytes at build time; sampled entries must re-derive to the same bytes
  // through the per-byte transform machinery it replaced.
  let index = brotli_mixed_dictionary_encode_index_min8()
  let mut checked = 0
  let mut bucket = 0
  while checked < 200 && bucket < brotli_dictionary_encode_hash_size {
    let mut entry = index.table[bucket]
    while entry >= 0 && checked < 200 {
      let length = index.lengths[entry]
      let output_length = index.output_lengths[entry]
      let offset = index.output_offsets[entry]
      for i in 0..<output_length {
        assert_eq(
          index.output_pool[offset + i],
          brotli_dictionary_transform_output_byte(
            length,
            index.word_indices[entry],
            index.transforms[entry],
            i,
          ),
        )
      }
      checked += 1
      entry = index.next[entry]
    }
    bucket += 1
  }
  assert_true(checked == 200)
  // The process-lifetime cache hands back one built index per profile.
  let again = brotli_mixed_dictionary_encode_index_min8()
  assert_true(physical_equal(index, again))
  let identity = brotli_identity_dictionary_encode_index()
  let identity_again = brotli_identity_dictionary_encode_index()
  assert_true(physical_equal(identity, identity_again))
}

///|
test "q3 natural profile searches shorter matches than q1/q2" {
  // q3 accepts 6-byte natural matches (closer to Google H3's short-match
  // reach); q1/q2 keep the 10-byte minimum that protects their fast
  // low-quality profiles, and q0 keeps its dedicated 8-byte minimum.
  assert_eq(brotli_natural_hash_config_for_quality(0).min_match_length, 8)
  assert_eq(brotli_natural_hash_config_for_quality(1).min_match_length, 10)
  assert_eq(brotli_natural_hash_config_for_quality(2).min_match_length, 10)
  assert_eq(brotli_natural_hash_config_for_quality(3).min_match_length, 6)
}

///|
test "command budget scaling uses explicit per-MiB flag across qualities" {
  let q3 = brotli_natural_hash_config_for_quality(3)
  assert_false(q3.scale_commands_by_mib)
  assert_eq(brotli_effective_max_commands(q3, 2097152), q3.max_commands)
  assert_true(q3.max_commands >= 2097152 / q3.min_match_length + 1)

  for quality in 4..<=8 {
    let intermediate = brotli_intermediate_hash_config_for_quality(quality)
    assert_true(intermediate.scale_commands_by_mib)
    assert_true(
      brotli_effective_max_commands(intermediate, 1048576) >=
      1048576 / intermediate.min_match_length + 1,
    )
    assert_true(
      brotli_effective_max_commands(intermediate, 2097152) >=
      2097152 / intermediate.min_match_length + 1,
    )
  }

  let q9 = brotli_high_quality_hash_config_for_quality(9)
  assert_true(q9.scale_commands_by_mib)
  assert_eq(brotli_effective_max_commands(q9, 1048576), 300000)
  assert_eq(brotli_effective_max_commands(q9, 1048577), 600000)
  assert_eq(brotli_effective_max_commands(q9, 2097152), 600000)

  let q10 = brotli_high_quality_hash_config_for_quality(10)
  assert_false(q10.scale_commands_by_mib)
  assert_eq(brotli_effective_max_commands(q10, 2097152), q10.max_commands)

  assert_false(brotli_four_byte_hash_config(q3).scale_commands_by_mib)
  assert_true(brotli_four_byte_hash_config(q9).scale_commands_by_mib)
  assert_false(brotli_bounded_shortest_path_config(q10).scale_commands_by_mib)
}

///|
test "command stream bit estimator scores entropy, distance codes, and extra bits" {
  let data = FixedArray::make(256, b'\x00')
  for i in 0..<256 {
    data[i] = i.to_byte()
  }
  // Single command with zero literals and implicit distance-0: single command
  // symbol costs 0 Huffman bits, no distance symbol is emitted, so the score
  // equals the command's exact insert + copy extra bits.
  let single_copy = brotli_make_encode_command_with_distance_code(
    0, 0, 20, 4, 0,
  )
  assert_false(brotli_command_uses_distance_symbol(single_copy))
  let single_copy_stream : Array[BrotliEncodeCommand] = [single_copy]
  assert_eq(
    brotli_estimate_command_stream_bits(data, single_copy_stream),
    single_copy.command.insert_extra_bits + single_copy.command.copy_extra_bits,
  )

  // Explicit long-distance command adds distance extra bits over implicit distance-0.
  let long_distance_copy = brotli_make_encode_command_with_distance_code(
    0, 0, 20, 200, 215,
  )
  assert_true(brotli_command_uses_distance_symbol(long_distance_copy))
  let long_distance_stream : Array[BrotliEncodeCommand] = [long_distance_copy]
  assert_eq(
    brotli_estimate_command_stream_bits(data, long_distance_stream),
    long_distance_copy.command.insert_extra_bits +
    long_distance_copy.command.copy_extra_bits +
    long_distance_copy.distance_prefix.insert_extra_bits,
  )
  assert_true(
    brotli_estimate_command_stream_bits(data, single_copy_stream) <
    brotli_estimate_command_stream_bits(data, long_distance_stream),
  )

  // Uniform 256-byte literals score much higher than a repeated-byte stream
  // (where 1 unique literal symbol has 0 Huffman bits) or a copy stream.
  let literal_only : Array[BrotliEncodeCommand] = [
    brotli_make_encode_command(0, 256, 0, 0, false),
  ]
  let repeated = FixedArray::make(256, b'A')
  let uniform_bits = brotli_estimate_command_stream_bits(data, literal_only)
  let repeated_bits = brotli_estimate_command_stream_bits(
    repeated, literal_only,
  )
  assert_eq(repeated_bits, literal_only[0].command.insert_extra_bits)
  assert_true(uniform_bits >= 256 * 8)
  assert_true(repeated_bits < uniform_bits)

  // Multi-command streams exercise command and distance Huffman histograms:
  // two identical (command, distance) symbols cost 0 Huffman bits, while two
  // distinct command symbols or two distinct 0-extra-bit distance codes add
  // 1 Huffman bit per occurrence (+2 bits).
  let copy_len8_d1 = brotli_make_encode_command_with_distance_code(
    0, 0, 8, 11, 1,
  )
  let copy_len8_d2 = brotli_make_encode_command_with_distance_code(
    0, 0, 8, 15, 2,
  )
  let copy_len9_d1 = brotli_make_encode_command_with_distance_code(
    0, 0, 9, 11, 1,
  )
  assert_eq(copy_len8_d1.command.symbol, copy_len8_d2.command.symbol)
  assert_true(copy_len8_d1.command.symbol != copy_len9_d1.command.symbol)
  assert_eq(copy_len8_d1.command.copy_extra_bits, 0)
  assert_eq(copy_len9_d1.command.copy_extra_bits, 0)
  assert_eq(copy_len8_d1.distance_prefix.insert_extra_bits, 0)
  assert_eq(copy_len8_d2.distance_prefix.insert_extra_bits, 0)
  let same_both = brotli_estimate_command_stream_bits(data, [
    copy_len8_d1, copy_len8_d1,
  ])
  let distinct_distance = brotli_estimate_command_stream_bits(data, [
    copy_len8_d1, copy_len8_d2,
  ])
  let distinct_command = brotli_estimate_command_stream_bits(data, [
    copy_len8_d1, copy_len9_d1,
  ])
  assert_eq(same_both, 0)
  assert_eq(distinct_distance, 2)
  assert_eq(distinct_command, 2)
}

///|
test "estimated candidate pickers handle option cases, winner selection, and ties" {
  let data = FixedArray::make(128, b'\x00')
  for i in 0..<128 {
    data[i] = i.to_byte()
  }
  let cheap_cmds : Array[BrotliEncodeCommand] = [
    brotli_make_encode_command_with_distance_code(0, 4, 124, 4, 1),
  ]
  let expensive_cmds : Array[BrotliEncodeCommand] = [
    brotli_make_encode_command(0, 128, 0, 0, false),
  ]
  let tie_cmds_a : Array[BrotliEncodeCommand] = [
    brotli_make_encode_command_with_distance_code(0, 4, 20, 4, 0),
  ]
  let tie_cmds_b : Array[BrotliEncodeCommand] = [
    brotli_make_encode_command_with_distance_code(4, 4, 20, 4, 0),
  ]
  assert_eq(
    brotli_estimate_command_stream_bits(data, tie_cmds_a),
    brotli_estimate_command_stream_bits(data, tie_cmds_b),
  )

  // Plain command-array picker: None/Some handling, lower-cost winner, and
  // tie-break keeping `first`.
  assert_true(brotli_pick_estimated_commands(data, None, None) is None)
  match brotli_pick_estimated_commands(data, Some(cheap_cmds), None) {
    Some(picked) => assert_true(physical_equal(picked, cheap_cmds))
    None => fail("expected first commands when second is None")
  }
  match brotli_pick_estimated_commands(data, None, Some(cheap_cmds)) {
    Some(picked) => assert_true(physical_equal(picked, cheap_cmds))
    None => fail("expected second commands when first is None")
  }
  match
    brotli_pick_estimated_commands(data, Some(expensive_cmds), Some(cheap_cmds)) {
    Some(picked) => assert_true(physical_equal(picked, cheap_cmds))
    None => fail("expected lower-cost second commands to win")
  }
  match
    brotli_pick_estimated_commands(data, Some(cheap_cmds), Some(expensive_cmds)) {
    Some(picked) => assert_true(physical_equal(picked, cheap_cmds))
    None => fail("expected lower-cost first commands to win")
  }
  match
    brotli_pick_estimated_commands(data, Some(tie_cmds_a), Some(tie_cmds_b)) {
    Some(picked) => assert_true(physical_equal(picked, tie_cmds_a))
    None => fail("expected tie to keep first commands")
  }

  // Command-candidate picker: also preserves the chosen candidate's cache.
  let cand_cheap : BrotliCommandCandidate = {
    commands: cheap_cmds,
    distance_cache: [4, 11, 15, 16],
  }
  let cand_expensive : BrotliCommandCandidate = {
    commands: expensive_cmds,
    distance_cache: [9, 8, 7, 6],
  }
  let cand_tie_a : BrotliCommandCandidate = {
    commands: tie_cmds_a,
    distance_cache: [1, 2, 3, 4],
  }
  let cand_tie_b : BrotliCommandCandidate = {
    commands: tie_cmds_b,
    distance_cache: [5, 6, 7, 8],
  }
  assert_true(brotli_pick_estimated_command_candidate(data, None, None) is None)
  match brotli_pick_estimated_command_candidate(data, Some(cand_cheap), None) {
    Some(picked) => assert_eq(picked.distance_cache[0], 4)
    None => fail("expected first candidate when second is None")
  }
  match brotli_pick_estimated_command_candidate(data, None, Some(cand_cheap)) {
    Some(picked) => assert_eq(picked.distance_cache[0], 4)
    None => fail("expected second candidate when first is None")
  }
  match
    brotli_pick_estimated_command_candidate(
      data,
      Some(cand_expensive),
      Some(cand_cheap),
    ) {
    Some(picked) => {
      assert_true(physical_equal(picked.commands, cheap_cmds))
      assert_eq(picked.distance_cache[0], 4)
    }
    None => fail("expected lower-cost second candidate to win")
  }
  match
    brotli_pick_estimated_command_candidate(
      data,
      Some(cand_cheap),
      Some(cand_expensive),
    ) {
    Some(picked) => {
      assert_true(physical_equal(picked.commands, cheap_cmds))
      assert_eq(picked.distance_cache[0], 4)
    }
    None => fail("expected lower-cost first candidate to win")
  }
  match
    brotli_pick_estimated_command_candidate(
      data,
      Some(cand_tie_a),
      Some(cand_tie_b),
    ) {
    Some(picked) => {
      assert_true(physical_equal(picked.commands, tie_cmds_a))
      assert_eq(picked.distance_cache[0], 1)
    }
    None => fail("expected tie to keep first candidate")
  }
}

///|
test "h_tree handles 350, 513, and 704 active Brotli command symbols without overflow" {
  for active in [350, 513, 704] {
    let freqs = FixedArray::make(@brotli.brotli_num_command_symbols, 0)
    for i in 0..<active {
      freqs[i] = i % 17 + 1
    }
    let (lengths, max_bits) = h_tree(
      freqs, @brotli.brotli_huffman_max_code_length,
    )
    assert_eq(lengths.length(), active)
    assert_true(
      max_bits > 0 && max_bits <= @brotli.brotli_huffman_max_code_length,
    )
    // Verify Kraft sum == 1 and decoder table builds cleanly.
    let table = @brotli.brotli_build_huffman_table(lengths, active, 8)
    assert_true(table.length() >= 256)
  }
}

///|
test "brotli_make_huffman_spec supports 513..=704 unique command symbols" {
  for count in [513, 600, 704] {
    let symbols = FixedArray::make(count, 0)
    for i in 0..<count {
      symbols[i] = i
    }
    let spec = brotli_make_huffman_spec(
      symbols, count, @brotli.brotli_num_command_symbols, @brotli.brotli_num_command_symbols,
    )
    assert_eq(spec.count, count)
    assert_false(spec.simple)
    // Verify the generated lengths form an exact Kraft-sum-1 canonical tree.
    let table = @brotli.brotli_build_huffman_table(
      spec.code_lengths,
      @brotli.brotli_num_command_symbols,
      8,
    )
    assert_true(table.length() >= 256)
  }
}

///|
test "BrotliBitWriter grows dynamically and handles zero-bit and Int64 positions" {
  let writer = BrotliBitWriter::new(0)
  writer.write_bits(0, 0)
  assert_eq(writer.bit_pos, 0L)
  writer.write_bits(5, 0x15)
  writer.write_bits(11, 0x3aa)
  writer.write_bytes([b'A', b'B', b'C', b'D'], 0, 4)
  let out = writer.finish()
  assert_eq(out.length(), 6)
  assert_eq(out[0], b'\x55')
  assert_eq(out[1], b'\x75')
  assert_eq(out[2], b'A')
  assert_eq(out[5], b'D')
  // Zero-width write at exact buffer boundary must not panic.
  let exact = BrotliBitWriter::new(1)
  exact.write_bits(8, 0xab)
  exact.write_bits(0, 0)
  assert_eq(exact.finish()[0], b'\xab')
  // write_from_bits grows target buffer as needed.
  let dst = BrotliBitWriter::new(0)
  dst.write_from_bits(out, 48L)
  assert_eq(dst.finish().length(), 6)
  // Large capacity helper does not overflow Int32 near 1 GiB.
  assert_true(brotli_encoded_capacity(1073741824) > 1073741824)
}

///|
test "q10/q11 4-byte hash reaches full 131072 table range on ASCII input" {
  let config4 = brotli_four_byte_hash_config(
    brotli_high_quality_hash_config_for_quality(10),
  )
  assert_eq(config4.table_size, 131072)
  let data = FixedArray::make(2048, b'\x00')
  let mut state : UInt32 = 12345
  for i in 0..<data.length() {
    state = state * 1664525U + 1013904223U
    // Printable ASCII 0x20..0x7e
    data[i] = (32 + (state >> 24).reinterpret_as_int() % 95).to_byte()
  }
  let mut upper_half_hits = 0
  let mut above_32k_hits = 0
  for pos in 0..<(data.length() - 3) {
    let h = brotli_match_hash(data, pos, config4)
    assert_true(h >= 0 && h < config4.table_size)
    if h >= 65536 {
      upper_half_hits += 1
    }
    if h >= 32768 {
      above_32k_hits += 1
    }
  }
  // Previously upper_half_hits and above_32k_hits were both 0 on ASCII.
  assert_true(upper_half_hits > 500)
  assert_true(above_32k_hits > 1000)
}

///|
test "BrotliStream enforces q10/q11 256 MiB cap incrementally on push" {
  let stream = BrotliStream::new(opts={
    ..BrotliOptions::default(),
    quality: 11,
  })
  stream.input_seen = brotli_hq_max_input_size
  try stream.push([b'a']) catch {
    @common.FbrError(code=InvalidZipData, ..) => ()
    _ => fail("expected InvalidZipData for q11 256 MiB cap")
  } noraise {
    _ => fail("expected incremental q11 256 MiB cap error")
  }
  assert_true(stream.failed)
}

///|
test "brotli_record_symbol preserves first-seen order and counts in O(1)" {
  let symbols = FixedArray::make(8, 0)
  let freqs = FixedArray::make(8, 0)
  let mut count = 0
  for sym in [5, 2, 5, 7, 2, 5, 0] {
    count = brotli_record_symbol(symbols, freqs, count, sym)
  }
  assert_eq(count, 4)
  assert_eq(symbols[0], 5)
  assert_eq(symbols[1], 2)
  assert_eq(symbols[2], 7)
  assert_eq(symbols[3], 0)
  assert_eq(freqs[5], 3)
  assert_eq(freqs[2], 2)
  assert_eq(freqs[7], 1)
  assert_eq(freqs[0], 1)
}

///|
test "context8 short-circuit does not bloat binary blocks or starve q9 splits and context16" {
  // 1) Binary-like >= 8192-byte block where all 8 UTF-8 context buckets are
  // populated, yet uniform byte distribution makes 8 UTF-8 trees strictly
  // larger than a single weighted literal tree.
  let bin = FixedArray::make(9000, b'\x00')
  let mut seed : UInt32 = 42
  for i in 0..<bin.length() {
    seed = seed * 1664525U + 1013904223U
    bin[i] = (seed >> 24).reinterpret_as_int().to_byte()
  }
  let bin_cmds : Array[BrotliEncodeCommand] = [
    brotli_make_encode_command(0, 8996, 4, 4, true),
  ]
  let ctx8_bin = match
    brotli_write_context8_lz77_metablock(bin, bin_cmds, true, 0, 0) {
    Some(w) => w
    None => fail("expected all 8 context buckets populated on binary input")
  }
  let ctx16_bin = match
    brotli_write_context16_lz77_metablock(bin, bin_cmds, true, 0, 0) {
    Some(w) => w
    None => fail("expected all 16 context buckets populated on binary input")
  }
  let best_q2_bin = brotli_write_best_lz77_metablock(
    bin, bin_cmds, true, 2, true, 0, 0,
  )
  let best_q4_bin = brotli_write_best_lz77_metablock(
    bin, bin_cmds, true, 4, true, 0, 0,
  )
  let best_q9_bin = brotli_write_best_lz77_metablock(
    bin, bin_cmds, true, 9, true, 0, 0,
  )
  assert_true(best_q2_bin.bit_pos < ctx16_bin.bit_pos)
  assert_true(best_q4_bin.bit_pos < ctx8_bin.bit_pos)
  assert_true(best_q9_bin.bit_pos < ctx8_bin.bit_pos)

  // 2) Rich 16-context UTF-8 >= 8192-byte block where each of the 16 context
  // buckets maps to a distinct literal byte -> context16 beats context8 at q9.
  let previous_2 : FixedArray[Int32] = [
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  ]
  let previous_1 : FixedArray[Int32] = [
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  ]
  let found = FixedArray::make(16, false)
  for p2 in 0..<256 {
    for p1 in 0..<256 {
      let tree = brotli_utf8_context_tree16(
        brotli_literal_context_id(2, p1, p2),
      )
      if !found[tree] {
        found[tree] = true
        previous_2[tree] = p2
        previous_1[tree] = p1
      }
    }
  }
  let ctx16_input = FixedArray::make(16 * 3 * 200, b'\x00')
  let mut off = 0
  for _ in 0..<200 {
    for tree in 0..<16 {
      ctx16_input[off] = previous_2[tree].to_byte()
      ctx16_input[off + 1] = previous_1[tree].to_byte()
      ctx16_input[off + 2] = (97 + tree).to_byte()
      off += 3
    }
  }
  let ctx16_cmds : Array[BrotliEncodeCommand] = [
    brotli_make_encode_command(0, ctx16_input.length() - 4, 4, 4, true),
  ]
  let ctx8_16 = match
    brotli_write_context8_lz77_metablock(ctx16_input, ctx16_cmds, true, 0, 0) {
    Some(w) => w
    None => fail("expected context8 on 16-context input")
  }
  let best_q9_16 = brotli_write_best_lz77_metablock(
    ctx16_input, ctx16_cmds, true, 9, true, 0, 0,
  )
  assert_true(best_q9_16.bit_pos < ctx8_16.bit_pos)
  // Verify the chosen q9 bitstream decodes back cleanly.
  let encoded = BrotliBitWriter::new(16 + best_q9_16.byte_len())
  brotli_encode_window_bits(encoded, 22)
  encoded.write_from_bits(best_q9_16.buf, best_q9_16.bit_pos)
  let decoded = @decode.unbrotli_sync(encoded.finish())
  assert_eq(decoded.length(), ctx16_input.length())
  for i in 0..<(ctx16_input.length() - 4) {
    assert_eq(decoded[i], ctx16_input[i])
  }

  // 3) Mixed-phase >= 8192-byte block at q9 where context8 IS beneficial
  // (saving > 0) yet a literal/command block split beats context8 decisively.
  // Both halves use lowercase consonants (same UTF-8 context bucket) with
  // disjoint alphabets, plus a small prefix populating all 8 UTF-8 buckets.
  let mixed = FixedArray::make(10000, b'\x00')
  let mut pos = 0
  // Populate all 8 UTF-8 context buckets with a tiny predictable prefix so
  // context8 has positive saving vs single-tree weighted.
  for _ in 0..<24 {
    for tree in 0..<8 {
      let src = tree * 2
      mixed[pos] = previous_2[src].to_byte()
      mixed[pos + 1] = previous_1[src].to_byte()
      mixed[pos + 2] = (65 + tree).to_byte()
      pos += 3
    }
  }
  // Phase 1: two lowercase consonants ('b', 'c') — both map to UTF-8 context
  // tree 7, so context8 merges Phase 1 and Phase 2 into one 4-symbol bucket.
  while pos < 5000 {
    mixed[pos] = if (pos & 1) == 0 { b'b' } else { b'c' }
    pos += 1
  }
  // Phase 2: two distinct lowercase consonants ('d', 'f') — also UTF-8 context
  // tree 7, so a 2-block literal split saves ~1 bit/literal (~4,500+ bits)
  // over context8.
  while pos < mixed.length() {
    mixed[pos] = if (pos & 1) == 0 { b'd' } else { b'f' }
    pos += 1
  }
  let mixed_cmds : Array[BrotliEncodeCommand] = [
    brotli_make_encode_command(0, mixed.length() - 4, 4, 4, true),
  ]
  let ctx8_mixed = match
    brotli_write_context8_lz77_metablock_if_beneficial(
      mixed, mixed_cmds, true, 0, 0, 0,
    ) {
    Some(c) => c
    None => fail("expected context8 to have positive saving on mixed block")
  }
  assert_true(ctx8_mixed.saving > 0)
  let best_q9_mixed = brotli_write_best_lz77_metablock(
    mixed, mixed_cmds, true, 9, true, 0, 0,
  )
  assert_true(best_q9_mixed.bit_pos < ctx8_mixed.writer.bit_pos)
  let encoded_mixed = BrotliBitWriter::new(16 + best_q9_mixed.byte_len())
  brotli_encode_window_bits(encoded_mixed, 22)
  encoded_mixed.write_from_bits(best_q9_mixed.buf, best_q9_mixed.bit_pos)
  let decoded_mixed = @decode.unbrotli_sync(encoded_mixed.finish())
  assert_eq(decoded_mixed.length(), mixed.length())
  for i in 0..<(mixed.length() - 4) {
    assert_eq(decoded_mixed[i], mixed[i])
  }
}
