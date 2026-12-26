///|
priv struct BrotliLiteralSet {
  symbols : FixedArray[Int32]
  count : Int32
}

///|
fn brotli_collect_unique_literals(
  data : FixedArray[Byte],
  length : Int32,
) -> BrotliLiteralSet? {
  let symbols = FixedArray::make(@brotli.brotli_num_literal_symbols, 0)
  let seen = FixedArray::make(@brotli.brotli_num_literal_symbols, false)
  let mut count = 0
  for i in 0..<length {
    let value = data[i].to_int()
    if !seen[value] {
      seen[value] = true
      symbols[count] = value
      count += 1
    }
  }
  Some({ symbols, count, })
}

///|
fn brotli_collect_unique_literals_range(
  data : FixedArray[Byte],
  start : Int32,
  end : Int32,
) -> BrotliLiteralSet? {
  let symbols = FixedArray::make(@brotli.brotli_num_literal_symbols, 0)
  let seen = FixedArray::make(@brotli.brotli_num_literal_symbols, false)
  let mut count = 0
  for i in start..<end {
    let value = data[i].to_int()
    if !seen[value] {
      seen[value] = true
      symbols[count] = value
      count += 1
    }
  }
  if count == 0 {
    None
  } else {
    Some({ symbols, count, })
  }
}

///|
fn brotli_literal_frequencies_range(
  data : FixedArray[Byte],
  start : Int32,
  end : Int32,
) -> FixedArray[Int32] {
  let frequencies = FixedArray::make(@brotli.brotli_num_literal_symbols, 0)
  for i in start..<end {
    frequencies[data[i].to_int()] += 1
  }
  frequencies
}

///|
fn brotli_split_literal_saving_bits_with_single(
  data : FixedArray[Byte],
  split : Int32,
  single_bits : Int32,
) -> Int32 {
  if split <= 0 || split >= data.length() {
    return 0
  }
  let first_frequencies = brotli_literal_frequencies_range(data, 0, split)
  let second_frequencies = brotli_literal_frequencies_range(
    data,
    split,
    data.length(),
  )
  let (first_lengths, _) = h_tree(
    first_frequencies, @brotli.brotli_huffman_max_code_length,
  )
  let (second_lengths, _) = h_tree(
    second_frequencies, @brotli.brotli_huffman_max_code_length,
  )
  if first_lengths.length() == 0 || second_lengths.length() == 0 {
    return 0
  }
  let split_bits = clen(first_frequencies, first_lengths) +
    clen(second_frequencies, second_lengths)
  single_bits - split_bits
}

///|
fn brotli_best_split_literal_point(data : FixedArray[Byte]) -> Int32 {
  let all_frequencies = brotli_literal_frequencies_range(data, 0, data.length())
  let (all_lengths, _) = h_tree(
    all_frequencies, @brotli.brotli_huffman_max_code_length,
  )
  if all_lengths.length() == 0 {
    return 0
  }
  let single_bits = clen(all_frequencies, all_lengths)
  let split_points = [
    data.length() / 4,
    data.length() / 2,
    data.length() * 3 / 4,
  ]
  let mut best_split = 0
  let mut best_saving = 384
  for i in 0..<split_points.length() {
    let saving = brotli_split_literal_saving_bits_with_single(
      data,
      split_points[i],
      single_bits,
    )
    if saving > best_saving {
      best_saving = saving
      best_split = split_points[i]
    }
  }
  best_split
}

///|
fn brotli_command_literal_count(commands : Array[BrotliEncodeCommand]) -> Int32 {
  let mut count = 0
  for i in 0..<commands.length() {
    count += commands[i].insert_length
  }
  count
}

///|
fn brotli_two_tree_saving(
  first_frequencies : FixedArray[Int32],
  second_frequencies : FixedArray[Int32],
  single_bits : Int32,
) -> Int32 {
  let (first_lengths, _) = h_tree(
    first_frequencies, @brotli.brotli_huffman_max_code_length,
  )
  let (second_lengths, _) = h_tree(
    second_frequencies, @brotli.brotli_huffman_max_code_length,
  )
  if first_lengths.length() == 0 || second_lengths.length() == 0 {
    return 0
  }
  single_bits -
  (
    clen(first_frequencies, first_lengths) +
    clen(second_frequencies, second_lengths)
  )
}

///|
/// Snapshot literal frequencies at each `split_points` boundary in one
/// command-stream pass. Returns a flat `(split_count + 1) × alphabet` table:
/// row `i` is the cumulative frequency up to `split_points[i]`, and the last
/// row is the total frequency over `0 .. literal_count`. Assumes
/// `split_points` is sorted ascending with values in `(0, literal_count)`.
fn brotli_split_literal_freq_snapshots(
  data : FixedArray[Byte],
  commands : Array[BrotliEncodeCommand],
  split_points : FixedArray[Int32],
  literal_count : Int32,
) -> FixedArray[Int32] {
  let alphabet = @brotli.brotli_num_literal_symbols
  let rows = split_points.length() + 1
  let snapshots = FixedArray::make(rows * alphabet, 0)
  let frequencies = FixedArray::make(alphabet, 0)
  let mut literal_index = 0
  let mut next_split_idx = 0
  for i in 0..<commands.length() {
    let command = commands[i]
    let start = command.insert_start
    let insert_length = command.insert_length
    for j in 0..<insert_length {
      while next_split_idx < split_points.length() &&
            literal_index == split_points[next_split_idx] {
        let row_offset = next_split_idx * alphabet
        for k in 0..<alphabet {
          snapshots[row_offset + k] = frequencies[k]
        }
        next_split_idx += 1
      }
      frequencies[data[start + j].to_int()] += 1
      literal_index += 1
    }
  }
  while next_split_idx < split_points.length() &&
        literal_index >= split_points[next_split_idx] {
    let row_offset = next_split_idx * alphabet
    for k in 0..<alphabet {
      snapshots[row_offset + k] = frequencies[k]
    }
    next_split_idx += 1
  }
  let total_offset = split_points.length() * alphabet
  for k in 0..<alphabet {
    snapshots[total_offset + k] = frequencies[k]
  }
  ignore(literal_count)
  snapshots
}

///|
fn brotli_best_command_literal_split_point_with_saving(
  data : FixedArray[Byte],
  commands : Array[BrotliEncodeCommand],
) -> (Int32, Int32) {
  let literal_count = brotli_command_literal_count(commands)
  if literal_count < 2048 {
    return (0, 0)
  }
  // Try three evenly spaced split points (1/4, 1/2, 3/4); broader candidate
  // sets (eighths) did not pay for themselves on Silesia.
  let split_points : FixedArray[Int32] = [
    literal_count / 4,
    literal_count / 2,
    literal_count * 3 / 4,
  ]
  // Build cumulative frequency snapshots at each split boundary in a single
  // pass instead of rescanning literals per candidate.
  let snapshots = brotli_split_literal_freq_snapshots(
    data, commands, split_points, literal_count,
  )
  let alphabet = @brotli.brotli_num_literal_symbols
  let total_offset = split_points.length() * alphabet
  let all_frequencies = FixedArray::make(alphabet, 0)
  for k in 0..<alphabet {
    all_frequencies[k] = snapshots[total_offset + k]
  }
  let (all_lengths, _) = h_tree(
    all_frequencies, @brotli.brotli_huffman_max_code_length,
  )
  if all_lengths.length() == 0 {
    return (0, 0)
  }
  let single_bits = clen(all_frequencies, all_lengths)
  let mut best_split = 0
  let mut best_saving = 384
  let first_frequencies = FixedArray::make(alphabet, 0)
  let second_frequencies = FixedArray::make(alphabet, 0)
  for i in 0..<split_points.length() {
    let split = split_points[i]
    if split <= 0 || split >= literal_count {
      continue
    }
    let row_offset = i * alphabet
    for k in 0..<alphabet {
      first_frequencies[k] = snapshots[row_offset + k]
      second_frequencies[k] = all_frequencies[k] - first_frequencies[k]
    }
    let saving = brotli_two_tree_saving(
      first_frequencies, second_frequencies, single_bits,
    )
    if saving > best_saving {
      best_saving = saving
      best_split = split
    }
  }
  if best_split > 0 {
    (best_split, best_saving)
  } else {
    (0, 0)
  }
}

///|
fn brotli_best_command_literal_split_point(
  data : FixedArray[Byte],
  commands : Array[BrotliEncodeCommand],
) -> Int32 {
  let (split, _) = brotli_best_command_literal_split_point_with_saving(
    data, commands,
  )
  split
}

///|
/// Snapshot command-symbol frequencies at candidate block boundaries. Row `i`
/// is the cumulative frequency before `split_points[i]`; the final row is the
/// complete command stream.
fn brotli_split_command_freq_snapshots(
  commands : Array[BrotliEncodeCommand],
  split_points : FixedArray[Int32],
) -> FixedArray[Int32] {
  let alphabet = @brotli.brotli_num_command_symbols
  let rows = split_points.length() + 1
  let snapshots = FixedArray::make(rows * alphabet, 0)
  let frequencies = FixedArray::make(alphabet, 0)
  let mut next_split_idx = 0
  for i in 0..<commands.length() {
    while next_split_idx < split_points.length() &&
          i == split_points[next_split_idx] {
      let row_offset = next_split_idx * alphabet
      for k in 0..<alphabet {
        snapshots[row_offset + k] = frequencies[k]
      }
      next_split_idx += 1
    }
    frequencies[commands[i].command.symbol] += 1
  }
  while next_split_idx < split_points.length() &&
        commands.length() >= split_points[next_split_idx] {
    let row_offset = next_split_idx * alphabet
    for k in 0..<alphabet {
      snapshots[row_offset + k] = frequencies[k]
    }
    next_split_idx += 1
  }
  let total_offset = split_points.length() * alphabet
  for k in 0..<alphabet {
    snapshots[total_offset + k] = frequencies[k]
  }
  snapshots
}

///|
fn brotli_histogram_payload_bits(frequencies : FixedArray[Int32]) -> Int32 {
  let mut nonzero = 0
  for i in 0..<frequencies.length() {
    if frequencies[i] > 0 {
      nonzero += 1
      if nonzero > 1 {
        break
      }
    }
  }
  if nonzero <= 1 {
    return 0
  }
  let (lengths, _) = h_tree(frequencies, @brotli.brotli_huffman_max_code_length)
  if lengths.length() == 0 {
    0
  } else {
    clen(frequencies, lengths)
  }
}

///|
fn brotli_best_command_block_split_point_with_saving(
  commands : Array[BrotliEncodeCommand],
) -> (Int32, Int32) {
  if commands.length() < 64 {
    return (0, 0)
  }
  let split_points : FixedArray[Int32] = [
    commands.length() / 4,
    commands.length() / 2,
    commands.length() * 3 / 4,
  ]
  let snapshots = brotli_split_command_freq_snapshots(commands, split_points)
  let alphabet = @brotli.brotli_num_command_symbols
  let total_offset = split_points.length() * alphabet
  let all_frequencies = FixedArray::make(alphabet, 0)
  for k in 0..<alphabet {
    all_frequencies[k] = snapshots[total_offset + k]
  }
  let single_bits = brotli_histogram_payload_bits(all_frequencies)
  let mut best_split = 0
  let mut best_saving = 384
  let first_frequencies = FixedArray::make(alphabet, 0)
  let second_frequencies = FixedArray::make(alphabet, 0)
  for i in 0..<split_points.length() {
    let split = split_points[i]
    if split <= 0 || split >= commands.length() {
      continue
    }
    let row_offset = i * alphabet
    for k in 0..<alphabet {
      first_frequencies[k] = snapshots[row_offset + k]
      second_frequencies[k] = all_frequencies[k] - first_frequencies[k]
    }
    let saving = single_bits -
      (
        brotli_histogram_payload_bits(first_frequencies) +
        brotli_histogram_payload_bits(second_frequencies)
      )
    if saving > best_saving {
      best_saving = saving
      best_split = split
    }
  }
  if best_split > 0 {
    (best_split, best_saving)
  } else {
    (0, 0)
  }
}

///|
fn brotli_command_distance_symbol_count(
  commands : Array[BrotliEncodeCommand],
) -> Int32 {
  let mut count = 0
  for i in 0..<commands.length() {
    if brotli_command_uses_distance_symbol(commands[i]) {
      count += 1
    }
  }
  count
}

///|
/// Snapshot explicit-distance frequencies at candidate distance-block
/// boundaries. Split points count only commands that actually read a distance
/// symbol; recent-distance short-code commands do not consume distance blocks.
fn brotli_split_distance_freq_snapshots(
  commands : Array[BrotliEncodeCommand],
  split_points : FixedArray[Int32],
  distance_count : Int32,
) -> FixedArray[Int32] {
  let alphabet = @brotli.brotli_distance_alphabet_size(0, 0, 24)
  let rows = split_points.length() + 1
  let snapshots = FixedArray::make(rows * alphabet, 0)
  let frequencies = FixedArray::make(alphabet, 0)
  let mut next_split_idx = 0
  let mut distance_index = 0
  for i in 0..<commands.length() {
    if !brotli_command_uses_distance_symbol(commands[i]) {
      continue
    }
    while next_split_idx < split_points.length() &&
          distance_index == split_points[next_split_idx] {
      let row_offset = next_split_idx * alphabet
      for k in 0..<alphabet {
        snapshots[row_offset + k] = frequencies[k]
      }
      next_split_idx += 1
    }
    frequencies[commands[i].distance_prefix.symbol] += 1
    distance_index += 1
  }
  while next_split_idx < split_points.length() &&
        distance_count >= split_points[next_split_idx] {
    let row_offset = next_split_idx * alphabet
    for k in 0..<alphabet {
      snapshots[row_offset + k] = frequencies[k]
    }
    next_split_idx += 1
  }
  let total_offset = split_points.length() * alphabet
  for k in 0..<alphabet {
    snapshots[total_offset + k] = frequencies[k]
  }
  snapshots
}

///|
fn brotli_best_distance_block_split_point_with_saving(
  commands : Array[BrotliEncodeCommand],
) -> (Int32, Int32) {
  let distance_count = brotli_command_distance_symbol_count(commands)
  if distance_count < 64 {
    return (0, 0)
  }
  let split_points : FixedArray[Int32] = [
    distance_count / 4,
    distance_count / 2,
    distance_count * 3 / 4,
  ]
  let snapshots = brotli_split_distance_freq_snapshots(
    commands, split_points, distance_count,
  )
  let alphabet = @brotli.brotli_distance_alphabet_size(0, 0, 24)
  let total_offset = split_points.length() * alphabet
  let all_frequencies = FixedArray::make(alphabet, 0)
  for k in 0..<alphabet {
    all_frequencies[k] = snapshots[total_offset + k]
  }
  let single_bits = brotli_histogram_payload_bits(all_frequencies)
  let mut best_split = 0
  let mut best_saving = 384
  let first_frequencies = FixedArray::make(alphabet, 0)
  let second_frequencies = FixedArray::make(alphabet, 0)
  for i in 0..<split_points.length() {
    let split = split_points[i]
    if split <= 0 || split >= distance_count {
      continue
    }
    let row_offset = i * alphabet
    for k in 0..<alphabet {
      first_frequencies[k] = snapshots[row_offset + k]
      second_frequencies[k] = all_frequencies[k] - first_frequencies[k]
    }
    let saving = single_bits -
      (
        brotli_histogram_payload_bits(first_frequencies) +
        brotli_histogram_payload_bits(second_frequencies)
      )
    if saving > best_saving {
      best_saving = saving
      best_split = split
    }
  }
  if best_split > 0 {
    (best_split, best_saving)
  } else {
    (0, 0)
  }
}

///|
fn brotli_block_length_prefix(
  length : Int32,
) -> BrotliCommandPrefix raise @common.FbrError {
  for symbol in 0..<@brotli.brotli_num_block_length_symbols {
    let extra_bits = @brotli.brotli_block_length_extra_bits[symbol]
    let extra = length - @brotli.brotli_block_length_bases[symbol]
    if extra >= 0 && extra < 1 << extra_bits {
      return {
        symbol,
        insert_extra: extra,
        copy_extra: 0,
        insert_extra_bits: extra_bits,
        copy_extra_bits: 0,
      }
    }
  }
  raise @common.fbr_err(
    BrotliInvalidMetablock,
    msg="invalid Brotli block length",
  )
}

///|
fn brotli_write_two_block_header(
  writer : BrotliBitWriter,
  first_length : Int32,
  second_length : Int32,
) -> (BrotliHuffmanSpec, BrotliCommandPrefix, BrotliCommandPrefix) raise @common.FbrError {
  let first_prefix = brotli_block_length_prefix(first_length)
  let second_prefix = brotli_block_length_prefix(second_length)
  let length_symbols = FixedArray::make(
    @brotli.brotli_num_block_length_symbols, 0,
  )
  let mut length_count = 0
  length_count = brotli_add_unique_symbol(
    length_symbols,
    length_count,
    first_prefix.symbol,
  )
  length_count = brotli_add_unique_symbol(
    length_symbols,
    length_count,
    second_prefix.symbol,
  )
  let length_spec = brotli_make_huffman_spec(
    length_symbols, length_count, @brotli.brotli_num_block_length_symbols, @brotli.brotli_num_block_length_symbols,
  )
  brotli_write_var_len_uint8(writer, 1) // two block types
  brotli_write_simple_one_symbol_huffman(writer, 1, 2)
  brotli_write_huffman_spec(writer, length_spec)
  let length_payloads = brotli_huffman_payload_table(length_spec)
  let first_payload = length_payloads[first_prefix.symbol]
  writer.write_bits(first_payload.insert_extra_bits, first_payload.insert_extra)
  writer.write_bits(first_prefix.insert_extra_bits, first_prefix.insert_extra)
  (length_spec, first_prefix, second_prefix)
}

///|
fn brotli_write_trivial_two_tree_context_map(
  writer : BrotliBitWriter,
) -> Unit raise @common.FbrError {
  brotli_write_var_len_uint8(writer, 1) // two literal trees
  writer.write_bits(1, 1) // use RLEMAX
  writer.write_bits(4, @brotli.brotli_literal_context_bits - 2)
  let symbols : FixedArray[Int32] = [0, 5, 6]
  let frequencies = FixedArray::make(7, 0)
  frequencies[0] = 1
  frequencies[5] = 2
  frequencies[6] = 1
  let spec = brotli_make_weighted_huffman_spec(symbols, 3, frequencies, 7, 7)
  brotli_write_huffman_spec(writer, spec)
  let payloads = brotli_huffman_payload_table(spec)
  let zero_payload = payloads[0]
  writer.write_bits(zero_payload.insert_extra_bits, zero_payload.insert_extra)
  let repeat_payload = payloads[5]
  writer.write_bits(
    repeat_payload.insert_extra_bits,
    repeat_payload.insert_extra,
  )
  writer.write_bits(5, 31)
  let one_payload = payloads[6]
  writer.write_bits(one_payload.insert_extra_bits, one_payload.insert_extra)
  writer.write_bits(
    repeat_payload.insert_extra_bits,
    repeat_payload.insert_extra,
  )
  writer.write_bits(5, 31)
  writer.write_bits(1, 1) // apply inverse move-to-front
}

///|
fn brotli_write_trivial_two_distance_context_map(
  writer : BrotliBitWriter,
) -> Unit raise @common.FbrError {
  brotli_write_var_len_uint8(writer, 1) // two distance trees
  writer.write_bits(1, 0) // no RLE prefix
  let symbols : FixedArray[Int32] = [0, 1]
  let spec = brotli_make_huffman_spec(symbols, 2, 2, 2)
  brotli_write_huffman_spec(writer, spec)
  let payloads = brotli_huffman_payload_table(spec)
  let contexts_per_block = 1 << @brotli.brotli_distance_context_bits
  for context in 0..<(contexts_per_block * 2) {
    let tree = if context < contexts_per_block { 0 } else { 1 }
    let payload = payloads[tree]
    writer.write_bits(payload.insert_extra_bits, payload.insert_extra)
  }
  writer.write_bits(1, 0) // no inverse move-to-front
}

///|
let brotli_context8_map_est_bits : Int32 = 100

///|
let brotli_context16_map_est_bits : Int32 = 180

///|
priv struct BrotliContextCandidate {
  writer : BrotliBitWriter
  saving : Int32
  single_bits : Int32
}

///|
/// Estimate the total bit cost (Huffman payload + tree header) of a built
/// literal `BrotliHuffmanSpec` without running `h_tree` a second time.
fn brotli_estimate_literal_spec_bits(
  spec : BrotliHuffmanSpec,
  frequencies : FixedArray[Int32],
) -> Int32 {
  if spec.simple {
    match spec.count {
      0 | 1 => 12
      2 => 20 + frequencies[spec.symbols[0]] + frequencies[spec.symbols[1]]
      3 =>
        28 +
        frequencies[spec.symbols[0]] +
        2 * (frequencies[spec.symbols[1]] + frequencies[spec.symbols[2]])
      _ =>
        37 +
        2 *
        (
          frequencies[spec.symbols[0]] +
          frequencies[spec.symbols[1]] +
          frequencies[spec.symbols[2]] +
          frequencies[spec.symbols[3]]
        )
    }
  } else {
    clen(frequencies, spec.code_lengths) + 48 + spec.count * 3
  }
}

///|
/// Estimate how many bits a multi-tree literal context model saves relative to
/// a single weighted literal Huffman tree (positive means the context model is
/// estimated smaller). Reuses the already-built per-context specs so `h_tree`
/// is never invoked twice per bucket.
fn brotli_context_specs_cost_and_single(
  literal_specs : Array[BrotliHuffmanSpec],
  literal_frequencies : Array[FixedArray[Int32]],
  context_map_bits : Int32,
) -> (Int32, Int32) {
  let alphabet = @brotli.brotli_num_literal_symbols
  let merged = FixedArray::make(alphabet, 0)
  let mut merged_active = 0
  let mut context_bits = context_map_bits
  for tree in 0..<literal_specs.length() {
    let freq = literal_frequencies[tree]
    context_bits += brotli_estimate_literal_spec_bits(literal_specs[tree], freq)
    for sym in 0..<alphabet {
      let count = freq[sym]
      if count > 0 {
        if merged[sym] == 0 {
          merged_active += 1
        }
        merged[sym] += count
      }
    }
  }
  let single_bits = if merged_active <= 1 {
    12
  } else {
    let payload = brotli_histogram_payload_bits(merged)
    let header = if merged_active <= 3 {
      4 + merged_active * 8
    } else if merged_active == 4 {
      37
    } else {
      48 + merged_active * 3
    }
    payload + header
  }
  (single_bits - context_bits, single_bits)
}

///|
fn brotli_context_specs_total_bits(
  literal_specs : Array[BrotliHuffmanSpec],
  literal_frequencies : Array[FixedArray[Int32]],
  context_map_bits : Int32,
) -> Int32 {
  let mut context_bits = context_map_bits
  for tree in 0..<literal_specs.length() {
    context_bits += brotli_estimate_literal_spec_bits(
      literal_specs[tree],
      literal_frequencies[tree],
    )
  }
  context_bits
}

///|
fn brotli_build_context_literal_specs(
  literal_sets : Array[BrotliLiteralSet],
  literal_frequencies : Array[FixedArray[Int32]],
) -> Array[BrotliHuffmanSpec] raise @common.FbrError {
  let literal_specs : Array[BrotliHuffmanSpec] = []
  for tree in 0..<literal_sets.length() {
    let literals = literal_sets[tree]
    literal_specs.push(
      brotli_make_weighted_huffman_spec(
        literals.symbols,
        literals.count,
        literal_frequencies[tree],
        @brotli.brotli_num_literal_symbols,
        @brotli.brotli_num_literal_symbols,
      ),
    )
  }
  literal_specs
}

///|
let brotli_utf8_context_lut2 : Bytes = b"\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x01\x01\x01\x01\x01\x01\x01\x01"

///|
let brotli_utf8_context_lut4 : Bytes = b"\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x01\x01\x01\x01\x01\x01\x01\x01\x01\x01\x01\x01\x01\x01\x01\x01\x01\x01\x01\x01\x01\x01\x01\x01\x01\x01\x01\x01\x01\x01\x01\x01\x02\x02\x02\x02\x02\x02\x02\x02\x02\x02\x02\x02\x03\x03\x03\x03\x03\x03\x03\x03"

///|
let brotli_utf8_context_lut8 : Bytes = b"\x00\x00\x00\x00\x00\x00\x01\x01\x01\x01\x01\x01\x02\x02\x02\x02\x02\x02\x02\x02\x02\x02\x02\x02\x03\x03\x03\x03\x03\x03\x03\x03\x03\x03\x03\x03\x04\x04\x04\x04\x04\x04\x04\x04\x05\x05\x05\x05\x05\x05\x05\x05\x05\x05\x05\x05\x06\x06\x06\x06\x07\x07\x07\x07"

///|
let brotli_utf8_context_lut16 : Bytes = b"\x00\x00\x00\x00\x01\x01\x01\x01\x02\x02\x02\x02\x03\x03\x03\x03\x04\x04\x04\x04\x05\x05\x05\x05\x06\x06\x06\x06\x07\x07\x07\x07\x08\x08\x08\x08\x09\x09\x09\x09\x0a\x0a\x0a\x0a\x0b\x0b\x0b\x0b\x0c\x0c\x0c\x0c\x0d\x0d\x0d\x0d\x0e\x0e\x0e\x0e\x0f\x0f\x0f\x0f"

///|
fn brotli_write_utf8_context_map_with_lut(
  writer : BrotliBitWriter,
  num_trees : Int32,
  lut : Bytes,
) -> Unit raise @common.FbrError {
  brotli_write_var_len_uint8(writer, num_trees - 1)
  writer.write_bits(1, 0) // no RLE prefix
  let symbols = FixedArray::makei(num_trees, fn(i) { i })
  let spec = brotli_make_huffman_spec(symbols, num_trees, num_trees, num_trees)
  brotli_write_huffman_spec(writer, spec)
  let payloads = brotli_huffman_payload_table(spec)
  for context in 0..<64 {
    let tree = lut[context].to_int()
    let payload = payloads[tree]
    writer.write_bits(payload.insert_extra_bits, payload.insert_extra)
  }
  writer.write_bits(1, 0) // no inverse move-to-front
}

///|
fn brotli_collect_command_literals_by_utf8_context(
  data : FixedArray[Byte],
  commands : Array[BrotliEncodeCommand],
  initial_previous_byte_1 : Int32,
  initial_previous_byte_2 : Int32,
  num_trees : Int32,
  lut : Bytes,
) -> (Array[BrotliLiteralSet], Array[FixedArray[Int32]], FixedArray[Byte])? {
  let symbols : Array[FixedArray[Int32]] = []
  let counts = FixedArray::make(num_trees, 0)
  let frequencies : Array[FixedArray[Int32]] = []
  let literal_trees = FixedArray::make(data.length(), b'\xff')
  for _ in 0..<num_trees {
    symbols.push(FixedArray::make(@brotli.brotli_num_literal_symbols, 0))
    frequencies.push(FixedArray::make(@brotli.brotli_num_literal_symbols, 0))
  }
  for i in 0..<commands.length() {
    let command = commands[i]
    for j in 0..<command.insert_length {
      let position = command.insert_start + j
      let previous_byte_1 = if position > 0 {
        data[position - 1].to_int()
      } else {
        initial_previous_byte_1
      }
      let previous_byte_2 = if position > 1 {
        data[position - 2].to_int()
      } else if position == 1 {
        initial_previous_byte_1
      } else {
        initial_previous_byte_2
      }
      let ctx = @brotli.brotli_literal_context_id(
        2, previous_byte_1, previous_byte_2,
      )
      let tree = lut[ctx].to_int()
      literal_trees[position] = tree.to_byte()
      let literal = data[position].to_int()
      counts[tree] = brotli_record_symbol(
        symbols[tree],
        frequencies[tree],
        counts[tree],
        literal,
      )
    }
  }
  let literal_sets : Array[BrotliLiteralSet] = []
  for tree in 0..<num_trees {
    if counts[tree] == 0 {
      return None
    }
    literal_sets.push({ symbols: symbols[tree], count: counts[tree], })
  }
  Some((literal_sets, frequencies, literal_trees))
}
