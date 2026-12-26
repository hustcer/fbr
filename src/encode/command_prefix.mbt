///|
priv struct BrotliCommandPrefix {
  symbol : Int32
  insert_extra : Int32
  copy_extra : Int32
  insert_extra_bits : Int32
  copy_extra_bits : Int32
}

///|
priv struct BrotliSingleCopyMatch {
  insert_length : Int32
  copy_length : Int32
  distance : Int32
  literal_symbols : FixedArray[Int32]
  literal_symbol_count : Int32
}

///|
priv struct BrotliEncodeCommand {
  insert_start : Int32
  insert_length : Int32
  copy_length : Int32
  output_length : Int32
  has_copy : Bool
  command : BrotliCommandPrefix
  distance_prefix : BrotliCommandPrefix
}

///|
priv struct BrotliCommandCandidate {
  commands : Array[BrotliEncodeCommand]
  distance_cache : FixedArray[Int32]
}

///|
fn brotli_commands_copy_bytes(commands : Array[BrotliEncodeCommand]) -> Int32 {
  let mut total = 0
  for i in 0..<commands.length() {
    if commands[i].has_copy {
      ignore(commands[i].copy_length)
      total += commands[i].output_length
    }
  }
  total
}

///|
fn brotli_command_uses_distance_symbol(command : BrotliEncodeCommand) -> Bool {
  // Equivalent to: command.has_copy &&
  //   @brotli.brotli_command_info(command.command.symbol).distance_code < 0
  // distance_code is < 0 iff cell_index (symbol >> 6) >= 2, i.e. symbol >= 128.
  // Avoids the per-command @brotli.brotli_prefix_offset linear sums when only the
  // distance-vs-implicit flag is needed.
  command.has_copy && command.command.symbol >= 128
}

///|
fn brotli_suffix_is_copy(
  data : FixedArray[Byte],
  insert_length : Int32,
  distance : Int32,
) -> Bool {
  for i in insert_length..<data.length() {
    if data[i] != data[i - distance] {
      return false
    }
  }
  true
}

///|
fn brotli_find_single_copy_match(
  data : FixedArray[Byte],
) -> BrotliSingleCopyMatch? {
  if data.length() < 3 {
    return None
  }
  let max_insert = if data.length() - 2 < 256 { data.length() - 2 } else { 256 }
  for insert_length in 1..<=max_insert {
    match brotli_collect_unique_literals(data, insert_length) {
      Some(literals) =>
        for distance in 1..<=insert_length {
          if brotli_suffix_is_copy(data, insert_length, distance) {
            return Some({
              insert_length,
              copy_length: data.length() - insert_length,
              distance,
              literal_symbols: literals.symbols,
              literal_symbol_count: literals.count,
            })
          }
        }
      None => ()
    }
  }
  None
}

///|
fn brotli_distance_prefix_for_distance(
  distance : Int32,
) -> BrotliCommandPrefix raise @common.FbrError {
  if distance <= 0 {
    raise @common.fbr_err(BrotliInvalidDistance, msg="invalid Brotli distance")
  }
  let extra_bits = @brotli.brotli_log2_floor_plus_one(distance + 3) - 2
  let split = 3 << extra_bits
  let half = if distance + 4 <= split { 0 } else { 1 }
  let offset = if half == 0 { (2 << extra_bits) - 3 } else { split - 3 }
  let symbol = @brotli.brotli_num_distance_short_codes +
    (extra_bits - 1) * 2 +
    half
  if symbol < @brotli.brotli_num_distance_short_codes ||
    symbol >= @brotli.brotli_distance_alphabet_size(0, 0, 24) {
    raise @common.fbr_err(
      BrotliInvalidDistance,
      msg="no Brotli distance prefix",
    )
  }
  {
    symbol,
    insert_extra: distance - offset,
    copy_extra: 0,
    insert_extra_bits: extra_bits,
    copy_extra_bits: 0,
  }
}

///|
fn brotli_distance_prefix_for_code(
  distance_code : Int32,
) -> BrotliCommandPrefix raise @common.FbrError {
  if distance_code < 0 {
    raise @common.fbr_err(
      BrotliInvalidDistance,
      msg="negative Brotli distance code",
    )
  }
  if distance_code < @brotli.brotli_num_distance_short_codes {
    return {
      symbol: distance_code,
      insert_extra: 0,
      copy_extra: 0,
      insert_extra_bits: 0,
      copy_extra_bits: 0,
    }
  }
  brotli_distance_prefix_for_distance(
    distance_code - @brotli.brotli_num_distance_short_codes + 1,
  )
}

///|
fn brotli_compute_distance_code(
  distance : Int32,
  max_distance : Int32,
  distance_cache : FixedArray[Int32],
) -> Int32 {
  if distance <= max_distance {
    let distance_plus_3 = distance + 3
    let offset0 = distance_plus_3 - distance_cache[0]
    let offset1 = distance_plus_3 - distance_cache[1]
    if distance == distance_cache[0] {
      return 0
    } else if distance == distance_cache[1] {
      return 1
    } else if offset0 >= 0 && offset0 < 7 {
      return (0x9750468 >> (4 * offset0)) & 0xf
    } else if offset1 >= 0 && offset1 < 7 {
      return (0xfdb1ace >> (4 * offset1)) & 0xf
    } else if distance == distance_cache[2] {
      return 2
    } else if distance == distance_cache[3] {
      return 3
    }
  }
  distance + @brotli.brotli_num_distance_short_codes - 1
}

///|
fn brotli_update_distance_cache(
  distance_cache : FixedArray[Int32],
  distance : Int32,
  distance_code : Int32,
) -> Unit {
  if distance_code > 0 {
    distance_cache[3] = distance_cache[2]
    distance_cache[2] = distance_cache[1]
    distance_cache[1] = distance_cache[0]
    distance_cache[0] = distance
  }
}

///|
fn brotli_copy_distance_cache(
  distance_cache : FixedArray[Int32],
) -> FixedArray[Int32] {
  [distance_cache[0], distance_cache[1], distance_cache[2], distance_cache[3]]
}

///|
fn brotli_commit_distance_cache(
  target : FixedArray[Int32],
  source : FixedArray[Int32],
) -> Unit {
  target[0] = source[0]
  target[1] = source[1]
  target[2] = source[2]
  target[3] = source[3]
}

///|
let brotli_command_prefix_code_count = 24

///|
fn brotli_command_prefix_table_index(
  mode : Int32,
  insert_code : Int32,
  copy_code : Int32,
) -> Int32 {
  (mode * brotli_command_prefix_code_count + insert_code) *
  brotli_command_prefix_code_count +
  copy_code
}

///|
let brotli_command_prefix_table : FixedArray[Int32] = {
  let code_count = brotli_command_prefix_code_count
  let table = FixedArray::make(3 * code_count * code_count, -1)
  for symbol in 0..<@brotli.brotli_num_command_symbols {
    let cell_index = symbol >> 6
    let cell_pos = @brotli.brotli_command_cell_pos[cell_index]
    let copy_code = ((cell_pos << 3) & 0x18) + (symbol & 0x7)
    let insert_code = (cell_pos & 0x18) + ((symbol >> 3) & 0x7)
    let mode = if cell_index >= 2 { 1 } else { 0 }
    let index = brotli_command_prefix_table_index(mode, insert_code, copy_code)
    if table[index] < 0 {
      table[index] = symbol
    }
    let insert_only_index = brotli_command_prefix_table_index(
      2, insert_code, copy_code,
    )
    if table[insert_only_index] < 0 {
      table[insert_only_index] = symbol
    }
  }
  table
}

///|
let brotli_insert_length_offsets : ReadOnlyArray[Int32] = [
  0, 1, 2, 3, 4, 5, 6, 8, 10, 14, 18, 26, 34, 50, 66, 98, 130, 194, 322, 578, 1090,
  2114, 6210, 22594,
]

///|
let brotli_copy_length_offsets : ReadOnlyArray[Int32] = [
  2, 3, 4, 5, 6, 7, 8, 9, 10, 12, 14, 18, 22, 30, 38, 54, 70, 102, 134, 198, 326,
  582, 1094, 2118,
]

///|
fn brotli_length_prefix_from_code(
  extra_bits : ReadOnlyArray[Int32],
  offsets : ReadOnlyArray[Int32],
  code : Int32,
  length : Int32,
) -> (Int32, Int32, Int32)? {
  if code < 0 || code >= extra_bits.length() {
    return None
  }
  let offset = offsets[code]
  let bits = extra_bits[code]
  if length >= offset && length < offset + (1 << bits) {
    Some((code, bits, length - offset))
  } else {
    None
  }
}

///|
fn brotli_insert_prefix_code_for_length(
  length : Int32,
) -> (Int32, Int32, Int32)? {
  if length < 0 {
    return None
  }
  let code = if length < 6 {
    length
  } else if length < 130 {
    let nbits = @brotli.brotli_log2_floor_plus_one(length - 2) - 2
    (nbits << 1) + ((length - 2) >> nbits) + 2
  } else if length < 2114 {
    @brotli.brotli_log2_floor_plus_one(length - 66) + 9
  } else if length < 6210 {
    21
  } else if length < 22594 {
    22
  } else {
    23
  }
  brotli_length_prefix_from_code(
    @brotli.brotli_insert_length_extra_bits, brotli_insert_length_offsets, code,
    length,
  )
}

///|
fn brotli_copy_prefix_code_for_length(length : Int32) -> (Int32, Int32, Int32)? {
  if length < 2 {
    return None
  }
  let code = if length < 10 {
    length - 2
  } else if length < 134 {
    let nbits = @brotli.brotli_log2_floor_plus_one(length - 6) - 2
    (nbits << 1) + ((length - 6) >> nbits) + 4
  } else if length < 2118 {
    @brotli.brotli_log2_floor_plus_one(length - 70) + 11
  } else {
    23
  }
  brotli_length_prefix_from_code(
    @brotli.brotli_copy_length_extra_bits, brotli_copy_length_offsets, code, length,
  )
}

///|
fn brotli_command_prefix_for_mode(
  insert_length : Int32,
  copy_length : Int32,
  mode : Int32,
) -> BrotliCommandPrefix raise @common.FbrError {
  match
    (
      brotli_insert_prefix_code_for_length(insert_length),
      brotli_copy_prefix_code_for_length(copy_length),
    ) {
    (
      Some((insert_code, insert_bits, insert_extra)),
      Some((copy_code, copy_bits, copy_extra)),
    ) => {
      let symbol = brotli_command_prefix_table[brotli_command_prefix_table_index(
          mode, insert_code, copy_code,
        )]
      if symbol >= 0 {
        return {
          symbol,
          insert_extra,
          copy_extra,
          insert_extra_bits: insert_bits,
          copy_extra_bits: copy_bits,
        }
      }
    }
    _ => ()
  }
  raise @common.fbr_err(BrotliInvalidMetablock, msg="no Brotli command prefix")
}

///|
fn brotli_find_command_prefix(
  insert_length : Int32,
  copy_length : Int32,
  explicit_distance : Bool,
) -> BrotliCommandPrefix raise @common.FbrError {
  brotli_command_prefix_for_mode(
    insert_length,
    copy_length,
    if explicit_distance {
      1
    } else {
      0
    },
  )
}

///|
fn brotli_find_insert_only_command_prefix(
  insert_length : Int32,
) -> BrotliCommandPrefix raise @common.FbrError {
  brotli_command_prefix_for_mode(insert_length, 2, 2)
}

///|
fn brotli_make_encode_command_with_distance_mode(
  insert_start : Int32,
  insert_length : Int32,
  copy_length : Int32,
  distance : Int32,
  has_copy : Bool,
  explicit_distance : Bool,
) -> BrotliEncodeCommand raise @common.FbrError {
  let command = if has_copy {
    brotli_find_command_prefix(insert_length, copy_length, explicit_distance)
  } else {
    brotli_find_insert_only_command_prefix(insert_length)
  }
  let distance_prefix = if has_copy && explicit_distance {
    brotli_distance_prefix_for_distance(distance)
  } else {
    brotli_distance_prefix_for_distance(1)
  }
  {
    insert_start,
    insert_length,
    copy_length,
    output_length: copy_length,
    has_copy,
    command,
    distance_prefix,
  }
}

///|
fn brotli_make_encode_command_with_distance_code(
  insert_start : Int32,
  insert_length : Int32,
  copy_length : Int32,
  distance : Int32,
  distance_code : Int32,
) -> BrotliEncodeCommand raise @common.FbrError {
  if distance_code == 0 {
    return brotli_make_encode_command_with_distance_mode(
      insert_start, insert_length, copy_length, distance, true, false,
    )
  }
  let command = brotli_find_command_prefix(insert_length, copy_length, true)
  {
    insert_start,
    insert_length,
    copy_length,
    output_length: copy_length,
    has_copy: true,
    command,
    distance_prefix: brotli_distance_prefix_for_code(distance_code),
  }
}

///|
fn[T] brotli_try_optional(f : () -> T raise @common.FbrError) -> T? {
  try f() catch {
    _ => None
  } noraise {
    value => Some(value)
  }
}

///|
fn brotli_try_make_encode_command_with_distance_code(
  insert_start : Int32,
  insert_length : Int32,
  copy_length : Int32,
  distance : Int32,
  distance_code : Int32,
) -> BrotliEncodeCommand? {
  brotli_try_optional(() => {
    brotli_make_encode_command_with_distance_code(
      insert_start, insert_length, copy_length, distance, distance_code,
    )
  })
}

///|
fn brotli_try_make_encode_command_with_distance_mode(
  insert_start : Int32,
  insert_length : Int32,
  copy_length : Int32,
  distance : Int32,
  has_copy : Bool,
  explicit_distance : Bool,
) -> BrotliEncodeCommand? {
  brotli_try_optional(() => {
    brotli_make_encode_command_with_distance_mode(
      insert_start, insert_length, copy_length, distance, has_copy, explicit_distance,
    )
  })
}

///|
fn brotli_make_encode_command(
  insert_start : Int32,
  insert_length : Int32,
  copy_length : Int32,
  distance : Int32,
  has_copy : Bool,
) -> BrotliEncodeCommand raise @common.FbrError {
  brotli_make_encode_command_with_distance_mode(
    insert_start, insert_length, copy_length, distance, has_copy, true,
  )
}

///|
fn brotli_make_dictionary_encode_command(
  insert_start : Int32,
  insert_length : Int32,
  word_length : Int32,
  output_length : Int32,
  distance : Int32,
) -> BrotliEncodeCommand raise @common.FbrError {
  let command = brotli_find_command_prefix(insert_length, word_length, true)
  {
    insert_start,
    insert_length,
    copy_length: word_length,
    output_length,
    has_copy: true,
    command,
    distance_prefix: brotli_distance_prefix_for_distance(distance),
  }
}

///|
fn brotli_literal_only_may_beat_stored(data : FixedArray[Byte]) -> Bool {
  if data.length() == 0 {
    return false
  }
  if brotli_count_unique_literals_up_to(data, 64) <= 64 {
    return true
  }
  let frequencies = FixedArray::make(@brotli.brotli_num_literal_symbols, 0)
  for i in 0..<data.length() {
    frequencies[data[i].to_int()] += 1
  }
  let (code_lengths, _) = h_tree(
    frequencies, @brotli.brotli_huffman_max_code_length,
  )
  if code_lengths.length() == 0 {
    return false
  }
  let mut literal_bits = 0
  for symbol in 0..<code_lengths.length() {
    literal_bits += frequencies[symbol] * code_lengths[symbol].to_int()
  }
  // Leave room for the meta-block, context maps, command/distance trees, and
  // literal-tree description before spending time writing the candidate.
  literal_bits + 1024 < data.length() * 8
}

///|
fn brotli_build_literal_only_command(
  data : FixedArray[Byte],
) -> Array[BrotliEncodeCommand]? {
  if data.length() == 0 || data.length() > 65536 {
    return None
  }
  if !brotli_literal_only_may_beat_stored(data) {
    return None
  }
  match
    brotli_try_optional(() => {
      brotli_make_encode_command(0, data.length(), 0, 0, false)
    }) {
    Some(command) => Some([command])
    None => None
  }
}
