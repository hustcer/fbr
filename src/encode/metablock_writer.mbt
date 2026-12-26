///|
fn brotli_write_split_literal_only_metablock(
  data : FixedArray[Byte],
  split : Int32,
  is_last : Bool,
) -> BrotliBitWriter? raise @common.FbrError {
  if split <= 0 || split >= data.length() {
    return None
  }
  let first_literals = match
    brotli_collect_unique_literals_range(data, 0, split) {
    Some(literals) => literals
    None => return None
  }
  let second_literals = match
    brotli_collect_unique_literals_range(data, split, data.length()) {
    Some(literals) => literals
    None => return None
  }
  let command = match brotli_build_literal_only_command(data) {
    Some(commands) => commands[0]
    None => return None
  }
  let first_frequencies = brotli_literal_frequencies_range(data, 0, split)
  let second_frequencies = brotli_literal_frequencies_range(
    data,
    split,
    data.length(),
  )
  let first_spec = brotli_make_weighted_huffman_spec(
    first_literals.symbols,
    first_literals.count,
    first_frequencies,
    @brotli.brotli_num_literal_symbols,
    @brotli.brotli_num_literal_symbols,
  )
  let second_spec = brotli_make_weighted_huffman_spec(
    second_literals.symbols,
    second_literals.count,
    second_frequencies,
    @brotli.brotli_num_literal_symbols,
    @brotli.brotli_num_literal_symbols,
  )
  let command_symbols : FixedArray[Int32] = [command.command.symbol]
  let command_spec = brotli_make_huffman_spec(
    command_symbols, 1, @brotli.brotli_num_command_symbols, @brotli.brotli_num_command_symbols,
  )
  let distance_symbols : FixedArray[Int32] = [0]
  let distance_spec = brotli_make_huffman_spec(
    distance_symbols,
    1,
    @brotli.brotli_distance_alphabet_size(0, 0, 24),
    @brotli.brotli_distance_alphabet_size(0, 0, 24),
  )
  let writer = BrotliBitWriter::new(256 + data.length() * 4)
  brotli_write_metablock_header(writer, data.length(), is_last, false)
  let (length_spec, _, second_prefix) = brotli_write_two_block_header(
    writer,
    split,
    data.length() - split,
  )
  writer.write_bits(1, 0) // one command block type
  writer.write_bits(1, 0) // one distance block type
  writer.write_bits(6, 0) // NPOSTFIX = 0, NDIRECT = 0
  writer.write_bits(2, 0) // LSB6 context mode for literal block 0
  writer.write_bits(2, 0) // LSB6 context mode for literal block 1
  brotli_write_trivial_two_tree_context_map(writer)
  writer.write_bits(1, 0) // distance context map has one tree
  brotli_write_huffman_spec(writer, first_spec)
  brotli_write_huffman_spec(writer, second_spec)
  brotli_write_huffman_spec(writer, command_spec)
  brotli_write_huffman_spec(writer, distance_spec)
  let first_payloads = brotli_huffman_payload_table(first_spec)
  let second_payloads = brotli_huffman_payload_table(second_spec)
  let command_payloads = brotli_huffman_payload_table(command_spec)
  let length_payloads = brotli_huffman_payload_table(length_spec)
  let command_payload = command_payloads[command.command.symbol]
  writer.write_bits(
    command_payload.insert_extra_bits,
    command_payload.insert_extra,
  )
  writer.write_bits(
    command.command.insert_extra_bits,
    command.command.insert_extra,
  )
  writer.write_bits(command.command.copy_extra_bits, command.command.copy_extra)
  for i in 0..<split {
    let payload = first_payloads[data[i].to_int()]
    writer.write_bits(payload.insert_extra_bits, payload.insert_extra)
  }
  let type_symbols : FixedArray[Int32] = [1]
  let type_payload = brotli_simple_huffman_payload(type_symbols, 1, 1)
  writer.write_bits(type_payload.insert_extra_bits, type_payload.insert_extra)
  let second_length_payload = length_payloads[second_prefix.symbol]
  writer.write_bits(
    second_length_payload.insert_extra_bits,
    second_length_payload.insert_extra,
  )
  writer.write_bits(second_prefix.insert_extra_bits, second_prefix.insert_extra)
  for i in split..<data.length() {
    let payload = second_payloads[data[i].to_int()]
    writer.write_bits(payload.insert_extra_bits, payload.insert_extra)
  }
  Some(writer)
}

///|
fn brotli_try_split_literal_only_metablock(
  data : FixedArray[Byte],
  is_last : Bool,
  best : BrotliBitWriter?,
) -> BrotliBitWriter? raise @common.FbrError {
  if data.length() < 2048 || data.length() > 65536 {
    return best
  }
  if !brotli_literal_only_may_beat_stored(data) {
    return best
  }
  let split = brotli_best_split_literal_point(data)
  let mut best = best
  if split > 0 {
    match brotli_write_split_literal_only_metablock(data, split, is_last) {
      Some(candidate) =>
        match best {
          Some(current) =>
            if candidate.bit_pos < current.bit_pos {
              best = Some(candidate)
            }
          None => best = Some(candidate)
        }
      None => ()
    }
  }
  best
}

///|
fn brotli_encode_single_copy_match(
  data : FixedArray[Byte],
  opts : BrotliOptions,
  match_ : BrotliSingleCopyMatch,
) -> FixedArray[Byte] raise @common.FbrError {
  let command = brotli_find_command_prefix(
    match_.insert_length,
    match_.copy_length,
    true,
  )
  let distance = brotli_distance_prefix_for_distance(match_.distance)
  let literal_spec = brotli_make_huffman_spec(
    match_.literal_symbols,
    match_.literal_symbol_count,
    @brotli.brotli_num_literal_symbols,
    @brotli.brotli_num_literal_symbols,
  )
  let writer = BrotliBitWriter::new(128 + match_.insert_length * 4)
  brotli_encode_window_bits(writer, opts.window_bits)
  brotli_write_metablock_header(writer, data.length(), true, false)
  writer.write_bits(1, 0) // one literal block type
  writer.write_bits(1, 0) // one command block type
  writer.write_bits(1, 0) // one distance block type
  writer.write_bits(6, 0) // NPOSTFIX = 0, NDIRECT = 0
  writer.write_bits(2, 0) // LSB6 literal context mode
  writer.write_bits(1, 0) // literal context map has one tree
  writer.write_bits(1, 0) // distance context map has one tree
  brotli_write_huffman_spec(writer, literal_spec)
  brotli_write_simple_one_symbol_huffman(writer, command.symbol, 10)
  brotli_write_simple_one_symbol_huffman(writer, distance.symbol, 6)
  writer.write_bits(command.insert_extra_bits, command.insert_extra)
  writer.write_bits(command.copy_extra_bits, command.copy_extra)
  for i in 0..<match_.insert_length {
    let payload = brotli_huffman_spec_payload(literal_spec, data[i].to_int())
    writer.write_bits(payload.insert_extra_bits, payload.insert_extra)
  }
  writer.write_bits(distance.insert_extra_bits, distance.insert_extra)
  writer.finish()
}

///|
fn brotli_encode_prefix_stored_single_copy_match(
  data : FixedArray[Byte],
  opts : BrotliOptions,
  match_ : BrotliSingleCopyMatch,
) -> FixedArray[Byte]? raise @common.FbrError {
  if match_.insert_length <= 0 || match_.copy_length <= 0 {
    return None
  }
  let command = match
    brotli_try_optional(() => {
      brotli_make_encode_command(
        0,
        0,
        match_.copy_length,
        match_.distance,
        true,
      )
    }) {
    Some(command) => command
    None => return None
  }
  let commands : Array[BrotliEncodeCommand] = []
  commands.push(command)
  let suffix = @brotli.slc(data, match_.insert_length, e=data.length())
  let body = BrotliBitWriter::new(
    128 + suffix.length() * 4 + commands.length() * 8,
  )
  brotli_write_simple_lz77_metablock(body, suffix, commands, true, true)
  let writer = BrotliBitWriter::new(data.length() + 32 + body.buf.length())
  brotli_encode_window_bits(writer, opts.window_bits)
  brotli_write_uncompressed_metablock(writer, data, 0, match_.insert_length)
  writer.write_from_bits(body.buf, body.bit_pos)
  Some(writer.finish())
}

///|
fn brotli_write_simple_lz77_metablock(
  writer : BrotliBitWriter,
  data : FixedArray[Byte],
  commands : Array[BrotliEncodeCommand],
  is_last : Bool,
  weighted : Bool,
) -> Unit raise @common.FbrError {
  // Single-pass literal collection + frequency tally.
  let literal_symbols = FixedArray::make(@brotli.brotli_num_literal_symbols, 0)
  let literal_frequencies = FixedArray::make(
    @brotli.brotli_num_literal_symbols, 0,
  )
  let mut literal_count = 0
  let command_symbols = FixedArray::make(@brotli.brotli_num_command_symbols, 0)
  let distance_symbols = FixedArray::make(
    @brotli.brotli_distance_alphabet_size(0, 0, 24),
    0,
  )
  let command_frequencies = FixedArray::make(
    @brotli.brotli_num_command_symbols, 0,
  )
  let distance_frequencies = FixedArray::make(
    @brotli.brotli_distance_alphabet_size(0, 0, 24),
    0,
  )
  let mut command_count = 0
  let mut distance_count = 0
  let commands_len = commands.length()
  for i in 0..<commands_len {
    let command = commands[i]
    let insert_start = command.insert_start
    let insert_length = command.insert_length
    for j in 0..<insert_length {
      let literal = data[insert_start + j].to_int()
      literal_count = brotli_record_symbol(
        literal_symbols, literal_frequencies, literal_count, literal,
      )
    }
    let cmd_symbol = command.command.symbol
    command_count = brotli_record_symbol(
      command_symbols, command_frequencies, command_count, cmd_symbol,
    )
    if brotli_command_uses_distance_symbol(command) {
      let dist_symbol = command.distance_prefix.symbol
      distance_count = brotli_record_symbol(
        distance_symbols, distance_frequencies, distance_count, dist_symbol,
      )
    }
  }
  if literal_count == 0 {
    literal_symbols[0] = 0
    literal_count = 1
  }
  if distance_count == 0 {
    distance_symbols[0] = 0
    distance_count = 1
  }
  let literal_spec = if weighted {
    brotli_make_weighted_huffman_spec(
      literal_symbols, literal_count, literal_frequencies, @brotli.brotli_num_literal_symbols,
      @brotli.brotli_num_literal_symbols,
    )
  } else {
    brotli_make_huffman_spec(
      literal_symbols, literal_count, @brotli.brotli_num_literal_symbols, @brotli.brotli_num_literal_symbols,
    )
  }
  let command_spec = if weighted {
    brotli_make_weighted_huffman_spec(
      command_symbols, command_count, command_frequencies, @brotli.brotli_num_command_symbols,
      @brotli.brotli_num_command_symbols,
    )
  } else {
    brotli_make_huffman_spec(
      command_symbols, command_count, @brotli.brotli_num_command_symbols, @brotli.brotli_num_command_symbols,
    )
  }
  let distance_spec = if weighted {
    brotli_make_weighted_huffman_spec(
      distance_symbols,
      distance_count,
      distance_frequencies,
      @brotli.brotli_distance_alphabet_size(0, 0, 24),
      @brotli.brotli_distance_alphabet_size(0, 0, 24),
    )
  } else {
    brotli_make_huffman_spec(
      distance_symbols,
      distance_count,
      @brotli.brotli_distance_alphabet_size(0, 0, 24),
      @brotli.brotli_distance_alphabet_size(0, 0, 24),
    )
  }
  brotli_write_metablock_header(writer, data.length(), is_last, false)
  writer.write_bits(1, 0) // one literal block type
  writer.write_bits(1, 0) // one command block type
  writer.write_bits(1, 0) // one distance block type
  writer.write_bits(6, 0) // NPOSTFIX = 0, NDIRECT = 0
  writer.write_bits(2, 0) // LSB6 literal context mode
  writer.write_bits(1, 0) // literal context map has one tree
  writer.write_bits(1, 0) // distance context map has one tree
  brotli_write_huffman_spec(writer, literal_spec)
  brotli_write_huffman_spec(writer, command_spec)
  brotli_write_huffman_spec(writer, distance_spec)
  let literal_payloads = brotli_huffman_payload_table(literal_spec)
  let command_payloads = brotli_huffman_payload_table(command_spec)
  let distance_payloads = brotli_huffman_payload_table(distance_spec)
  for i in 0..<commands.length() {
    let command = commands[i]
    let command_payload = command_payloads[command.command.symbol]
    writer.write_bits(
      command_payload.insert_extra_bits,
      command_payload.insert_extra,
    )
    writer.write_bits(
      command.command.insert_extra_bits,
      command.command.insert_extra,
    )
    writer.write_bits(
      command.command.copy_extra_bits,
      command.command.copy_extra,
    )
    for j in 0..<command.insert_length {
      let literal = data[command.insert_start + j].to_int()
      let literal_payload = literal_payloads[literal]
      writer.write_bits(
        literal_payload.insert_extra_bits,
        literal_payload.insert_extra,
      )
    }
    if brotli_command_uses_distance_symbol(command) {
      let distance_payload = distance_payloads[command.distance_prefix.symbol]
      writer.write_bits(
        distance_payload.insert_extra_bits,
        distance_payload.insert_extra,
      )
      writer.write_bits(
        command.distance_prefix.insert_extra_bits,
        command.distance_prefix.insert_extra,
      )
    }
  }
}

///|
fn brotli_pick_smaller_writer(
  best : BrotliBitWriter,
  candidate : BrotliBitWriter?,
) -> BrotliBitWriter {
  match candidate {
    Some(writer) => if writer.bit_pos < best.bit_pos { writer } else { best }
    None => best
  }
}

///|
/// Evaluate literal, command, and distance block-split candidates whose
/// estimated bit savings exceed `min_saving` (0 on the single-tree fallback
/// path; `ctx8.saving` when competing against an already-built `context8`
/// candidate).
fn brotli_try_split_lz77_candidates(
  data : FixedArray[Byte],
  commands : Array[BrotliEncodeCommand],
  is_last : Bool,
  quality : Int32,
  initial_best : BrotliBitWriter,
  min_saving : Int32,
) -> BrotliBitWriter raise @common.FbrError {
  let mut best = initial_best
  let (split, split_saving) = if brotli_use_literal_split_lz77_candidate(
      quality,
    ) {
    brotli_best_command_literal_split_point_with_saving(data, commands)
  } else {
    (0, 0)
  }
  if split > 0 && split_saving > min_saving {
    best = brotli_pick_smaller_writer(
      best,
      brotli_write_split_lz77_metablock(data, commands, split, is_last),
    )
  }
  if brotli_use_command_distance_split_lz77_candidates(quality) {
    let (command_split, command_saving) = brotli_best_command_block_split_point_with_saving(
      commands,
    )
    let (distance_split, distance_saving) = brotli_best_distance_block_split_point_with_saving(
      commands,
    )
    if split > 0 &&
      command_split > 0 &&
      split_saving + command_saving > min_saving {
      best = brotli_pick_smaller_writer(
        best,
        brotli_write_literal_command_split_lz77_metablock(
          data, commands, split, command_split, is_last,
        ),
      )
    }
    if command_split > 0 && command_saving > min_saving {
      best = brotli_pick_smaller_writer(
        best,
        brotli_write_command_split_lz77_metablock(
          data, commands, command_split, is_last,
        ),
      )
    }
    if distance_split > 0 && distance_saving > min_saving {
      best = brotli_pick_smaller_writer(
        best,
        brotli_write_distance_split_lz77_metablock(
          data, commands, distance_split, is_last,
        ),
      )
    }
    if split > 0 &&
      distance_split > 0 &&
      split_saving + distance_saving > min_saving {
      best = brotli_pick_smaller_writer(
        best,
        brotli_write_literal_distance_split_lz77_metablock(
          data, commands, split, distance_split, is_last,
        ),
      )
    }
    if command_split > 0 &&
      distance_split > 0 &&
      command_saving + distance_saving > min_saving {
      best = brotli_pick_smaller_writer(
        best,
        brotli_write_command_distance_split_lz77_metablock(
          data, commands, command_split, distance_split, is_last,
        ),
      )
    }
  }
  best
}

///|
fn brotli_write_best_lz77_metablock(
  data : FixedArray[Byte],
  commands : Array[BrotliEncodeCommand],
  is_last : Bool,
  quality : Int32,
  allow_contexts : Bool,
  initial_previous_byte_1 : Int32,
  initial_previous_byte_2 : Int32,
) -> BrotliBitWriter raise @common.FbrError {
  let mut skip_context16 = false
  let mut skip_context8 = false
  if allow_contexts &&
    brotli_use_context16_first_low_quality_candidate(quality, data.length()) {
    if commands.length() != 1 || commands[0].has_copy {
      match
        brotli_write_context16_lz77_metablock_if_beneficial(
          data, commands, is_last, initial_previous_byte_1, initial_previous_byte_2,
          0,
        ) {
        Some(candidate) => return candidate
        None => skip_context16 = true
      }
    }
  }
  if allow_contexts &&
    brotli_use_context8_first_lz77_candidate(quality, data.length()) {
    match
      brotli_write_context8_lz77_metablock_if_beneficial(
        data, commands, is_last, initial_previous_byte_1, initial_previous_byte_2,
        0,
      ) {
      Some(ctx8) => {
        if quality <= 8 {
          return ctx8.writer
        }
        // For q9..q11, avoid starving richer context16 and block-split
        // candidates: only emit them when their frequency-only estimated
        // saving actually beats context8, preserving speed on homogeneous
        // text while recovering ratio on mixed-phase or rich UTF-8 inputs.
        let mut best = ctx8.writer
        if brotli_use_context16_lz77_candidate(quality) {
          best = brotli_pick_smaller_writer(
            best,
            brotli_write_context16_lz77_metablock_if_beneficial(
              data,
              commands,
              is_last,
              initial_previous_byte_1,
              initial_previous_byte_2,
              ctx8.saving,
              known_single_bits=ctx8.single_bits,
            ),
          )
        }
        return brotli_try_split_lz77_candidates(
          data,
          commands,
          is_last,
          quality,
          best,
          ctx8.saving,
        )
      }
      None => skip_context8 = true
    }
  }
  let weighted = BrotliBitWriter::new(
    128 + data.length() * 4 + commands.length() * 8,
  )
  brotli_write_simple_lz77_metablock(weighted, data, commands, is_last, true)
  if commands.length() == 1 &&
    !commands[0].has_copy &&
    brotli_count_unique_literals_up_to(data, 16) > 16 {
    return weighted
  }
  if quality <= 2 && data.length() >= 262144 {
    return weighted
  }
  let mut best = weighted
  if quality <= 2 && data.length() >= 8192 {
    let split = brotli_best_command_literal_split_point(data, commands)
    if quality > 1 && split > 0 {
      best = brotli_pick_smaller_writer(
        best,
        brotli_write_split_lz77_metablock(data, commands, split, is_last),
      )
    }
    if allow_contexts {
      let context_candidate = if quality == 1 {
        brotli_write_context8_lz77_metablock(
          data, commands, is_last, initial_previous_byte_1, initial_previous_byte_2,
        )
      } else if !skip_context16 {
        brotli_write_context16_lz77_metablock(
          data, commands, is_last, initial_previous_byte_1, initial_previous_byte_2,
        )
      } else {
        None
      }
      best = brotli_pick_smaller_writer(best, context_candidate)
    }
    return best
  }
  // Fixed (un-weighted) Huffman and 2-tree context candidates almost never
  // beat the weighted single-tree or richer context candidates on inputs
  // large enough to reach this path: weighted has the same structure with
  // better code-length costs, and the 2-tree context map's metadata
  // overhead outweighs the literal savings versus context4/8/16. Skip
  // them at quality >= 3 to remove two full per-command writer passes
  // (verified zero size change on silesia-128k q9/q11).
  if quality < 3 {
    let fixed = BrotliBitWriter::new(
      128 + data.length() * 4 + commands.length() * 8,
    )
    brotli_write_simple_lz77_metablock(fixed, data, commands, is_last, false)
    if fixed.bit_pos < best.bit_pos {
      best = fixed
    }
  }
  best = brotli_try_split_lz77_candidates(
    data, commands, is_last, quality, best, 0,
  )
  if allow_contexts && quality < 3 {
    best = brotli_pick_smaller_writer(
      best,
      brotli_write_context_lz77_metablock(
        data, commands, is_last, initial_previous_byte_1, initial_previous_byte_2,
      ),
    )
  }
  if allow_contexts {
    if brotli_use_context4_lz77_candidate(quality) {
      best = brotli_pick_smaller_writer(
        best,
        brotli_write_context4_lz77_metablock(
          data, commands, is_last, initial_previous_byte_1, initial_previous_byte_2,
        ),
      )
    }
    if !skip_context8 {
      best = brotli_pick_smaller_writer(
        best,
        brotli_write_context8_lz77_metablock(
          data, commands, is_last, initial_previous_byte_1, initial_previous_byte_2,
        ),
      )
    }
    if !skip_context16 && brotli_use_context16_lz77_candidate(quality) {
      best = brotli_pick_smaller_writer(
        best,
        brotli_write_context16_lz77_metablock_if_beneficial(
          data, commands, is_last, initial_previous_byte_1, initial_previous_byte_2,
          0,
        ),
      )
    }
  }
  best
}

///|
fn brotli_write_optional_two_block_header(
  writer : BrotliBitWriter,
  split : Int32,
  total : Int32,
) -> (BrotliCommandPrefix, BrotliCommandPrefix)? raise @common.FbrError {
  if split > 0 {
    let (spec, _, prefix) = brotli_write_two_block_header(
      writer,
      split,
      total - split,
    )
    let table = brotli_huffman_payload_table(spec)
    Some((table[prefix.symbol], prefix))
  } else {
    writer.write_bits(1, 0)
    None
  }
}

///|
fn brotli_write_block_switch(
  writer : BrotliBitWriter,
  type_payload : BrotliCommandPrefix,
  second_length_payload : BrotliCommandPrefix,
  second_prefix : BrotliCommandPrefix,
) -> Unit {
  writer.write_bits(type_payload.insert_extra_bits, type_payload.insert_extra)
  writer.write_bits(
    second_length_payload.insert_extra_bits,
    second_length_payload.insert_extra,
  )
  writer.write_bits(second_prefix.insert_extra_bits, second_prefix.insert_extra)
}

///|
/// Unified 2-way block-split LZ77 meta-block writer.
///
/// Any subset of `(literal_split, command_split, distance_split)` may be active
/// (`> 0`); `0` leaves that stream on a single block type.
fn brotli_write_block_split_lz77_metablock(
  data : FixedArray[Byte],
  commands : Array[BrotliEncodeCommand],
  literal_split : Int32,
  command_split : Int32,
  distance_split : Int32,
  is_last : Bool,
) -> BrotliBitWriter? raise @common.FbrError {
  let split_lit = literal_split > 0
  let split_cmd = command_split > 0
  let split_dist = distance_split > 0
  let literal_total = if split_lit {
    brotli_command_literal_count(commands)
  } else {
    0
  }
  let distance_total = if split_dist {
    brotli_command_distance_symbol_count(commands)
  } else {
    0
  }
  if (split_lit && literal_split >= literal_total) ||
    (split_cmd && command_split >= commands.length()) ||
    (split_dist && distance_split >= distance_total) {
    return None
  }
  if split_lit {
    let mut has_copy = false
    for i in 0..<commands.length() {
      if commands[i].has_copy {
        has_copy = true
        break
      }
    }
    if !has_copy {
      return None
    }
  }
  let lit_alpha = @brotli.brotli_num_literal_symbols
  let cmd_alpha = @brotli.brotli_num_command_symbols
  let dist_alpha = @brotli.brotli_distance_alphabet_size(0, 0, 24)

  let lit0_syms = FixedArray::make(lit_alpha, 0)
  let lit0_freq = FixedArray::make(lit_alpha, 0)
  let lit1_syms = if split_lit { FixedArray::make(lit_alpha, 0) } else { [] }
  let lit1_freq = if split_lit { FixedArray::make(lit_alpha, 0) } else { [] }
  let cmd0_syms = FixedArray::make(cmd_alpha, 0)
  let cmd0_freq = FixedArray::make(cmd_alpha, 0)
  let cmd1_syms = if split_cmd { FixedArray::make(cmd_alpha, 0) } else { [] }
  let cmd1_freq = if split_cmd { FixedArray::make(cmd_alpha, 0) } else { [] }
  let dist0_syms = FixedArray::make(dist_alpha, 0)
  let dist0_freq = FixedArray::make(dist_alpha, 0)
  let dist1_syms = if split_dist { FixedArray::make(dist_alpha, 0) } else { [] }
  let dist1_freq = if split_dist { FixedArray::make(dist_alpha, 0) } else { [] }

  let mut lit0_cnt = 0
  let mut lit1_cnt = 0
  let mut cmd0_cnt = 0
  let mut cmd1_cnt = 0
  let mut dist0_cnt = 0
  let mut dist1_cnt = 0
  let mut lit_idx = 0
  let mut dist_idx = 0
  for i in 0..<commands.length() {
    let command = commands[i]
    for j in 0..<command.insert_length {
      let literal = data[command.insert_start + j].to_int()
      if !split_lit || lit_idx < literal_split {
        lit0_cnt = brotli_record_symbol(lit0_syms, lit0_freq, lit0_cnt, literal)
      } else {
        lit1_cnt = brotli_record_symbol(lit1_syms, lit1_freq, lit1_cnt, literal)
      }
      lit_idx += 1
    }
    let cmd_sym = command.command.symbol
    if !split_cmd || i < command_split {
      cmd0_cnt = brotli_record_symbol(cmd0_syms, cmd0_freq, cmd0_cnt, cmd_sym)
    } else {
      cmd1_cnt = brotli_record_symbol(cmd1_syms, cmd1_freq, cmd1_cnt, cmd_sym)
    }
    if brotli_command_uses_distance_symbol(command) {
      let dist_sym = command.distance_prefix.symbol
      if !split_dist || dist_idx < distance_split {
        dist0_cnt = brotli_record_symbol(
          dist0_syms, dist0_freq, dist0_cnt, dist_sym,
        )
      } else {
        dist1_cnt = brotli_record_symbol(
          dist1_syms, dist1_freq, dist1_cnt, dist_sym,
        )
      }
      dist_idx += 1
    }
  }
  if (split_lit && (lit0_cnt == 0 || lit1_cnt == 0)) ||
    (split_cmd && (cmd0_cnt == 0 || cmd1_cnt == 0)) ||
    (split_dist && (dist0_cnt == 0 || dist1_cnt == 0)) {
    return None
  }
  if !split_lit && lit0_cnt == 0 {
    lit0_syms[0] = 0
    lit0_cnt = 1
  }
  if !split_dist && dist0_cnt == 0 {
    dist0_syms[0] = 0
    dist0_cnt = 1
  }

  let lit0_spec = brotli_make_weighted_huffman_spec(
    lit0_syms, lit0_cnt, lit0_freq, lit_alpha, lit_alpha,
  )
  let lit1_spec = if split_lit {
    Some(
      brotli_make_weighted_huffman_spec(
        lit1_syms, lit1_cnt, lit1_freq, lit_alpha, lit_alpha,
      ),
    )
  } else {
    None
  }
  let cmd0_spec = brotli_make_weighted_huffman_spec(
    cmd0_syms, cmd0_cnt, cmd0_freq, cmd_alpha, cmd_alpha,
  )
  let cmd1_spec = if split_cmd {
    Some(
      brotli_make_weighted_huffman_spec(
        cmd1_syms, cmd1_cnt, cmd1_freq, cmd_alpha, cmd_alpha,
      ),
    )
  } else {
    None
  }
  let dist0_spec = brotli_make_weighted_huffman_spec(
    dist0_syms, dist0_cnt, dist0_freq, dist_alpha, dist_alpha,
  )
  let dist1_spec = if split_dist {
    Some(
      brotli_make_weighted_huffman_spec(
        dist1_syms, dist1_cnt, dist1_freq, dist_alpha, dist_alpha,
      ),
    )
  } else {
    None
  }

  let writer = BrotliBitWriter::new(
    256 + data.length() * 4 + commands.length() * 8,
  )
  brotli_write_metablock_header(writer, data.length(), is_last, false)
  let lit_switch = brotli_write_optional_two_block_header(
    writer, literal_split, literal_total,
  )
  let cmd_switch = brotli_write_optional_two_block_header(
    writer,
    command_split,
    commands.length(),
  )
  let dist_switch = brotli_write_optional_two_block_header(
    writer, distance_split, distance_total,
  )
  writer.write_bits(6, 0) // NPOSTFIX = 0, NDIRECT = 0
  writer.write_bits(2, 0) // LSB6 literal context mode (block 0)
  if split_lit {
    writer.write_bits(2, 0) // LSB6 literal context mode (block 1)
    brotli_write_trivial_two_tree_context_map(writer)
  } else {
    writer.write_bits(1, 0) // literal context map has one tree
  }
  if split_dist {
    brotli_write_trivial_two_distance_context_map(writer)
  } else {
    writer.write_bits(1, 0) // distance context map has one tree
  }

  brotli_write_huffman_spec(writer, lit0_spec)
  if lit1_spec is Some(s) {
    brotli_write_huffman_spec(writer, s)
  }
  brotli_write_huffman_spec(writer, cmd0_spec)
  if cmd1_spec is Some(s) {
    brotli_write_huffman_spec(writer, s)
  }
  brotli_write_huffman_spec(writer, dist0_spec)
  if dist1_spec is Some(s) {
    brotli_write_huffman_spec(writer, s)
  }

  let lit0_payloads = brotli_huffman_payload_table(lit0_spec)
  let lit1_payloads = match lit1_spec {
    Some(s) => brotli_huffman_payload_table(s)
    None => lit0_payloads
  }
  let cmd0_payloads = brotli_huffman_payload_table(cmd0_spec)
  let cmd1_payloads = match cmd1_spec {
    Some(s) => brotli_huffman_payload_table(s)
    None => cmd0_payloads
  }
  let dist0_payloads = brotli_huffman_payload_table(dist0_spec)
  let dist1_payloads = match dist1_spec {
    Some(s) => brotli_huffman_payload_table(s)
    None => dist0_payloads
  }
  let type_symbols : FixedArray[Int32] = [1]
  let type_payload = brotli_simple_huffman_payload(type_symbols, 1, 1)

  lit_idx = 0
  dist_idx = 0
  for i in 0..<commands.length() {
    let command = commands[i]
    if split_cmd && i == command_split {
      if cmd_switch is Some((len_payload, prefix)) {
        brotli_write_block_switch(writer, type_payload, len_payload, prefix)
      }
    }
    let command_payload = if !split_cmd || i < command_split {
      cmd0_payloads[command.command.symbol]
    } else {
      cmd1_payloads[command.command.symbol]
    }
    writer.write_bits(
      command_payload.insert_extra_bits,
      command_payload.insert_extra,
    )
    writer.write_bits(
      command.command.insert_extra_bits,
      command.command.insert_extra,
    )
    writer.write_bits(
      command.command.copy_extra_bits,
      command.command.copy_extra,
    )
    for j in 0..<command.insert_length {
      if split_lit && lit_idx == literal_split {
        if lit_switch is Some((len_payload, prefix)) {
          brotli_write_block_switch(writer, type_payload, len_payload, prefix)
        }
      }
      let literal = data[command.insert_start + j].to_int()
      let literal_payload = if !split_lit || lit_idx < literal_split {
        lit0_payloads[literal]
      } else {
        lit1_payloads[literal]
      }
      writer.write_bits(
        literal_payload.insert_extra_bits,
        literal_payload.insert_extra,
      )
      lit_idx += 1
    }
    if brotli_command_uses_distance_symbol(command) {
      if split_dist && dist_idx == distance_split {
        if dist_switch is Some((len_payload, prefix)) {
          brotli_write_block_switch(writer, type_payload, len_payload, prefix)
        }
      }
      let distance_payload = if !split_dist || dist_idx < distance_split {
        dist0_payloads[command.distance_prefix.symbol]
      } else {
        dist1_payloads[command.distance_prefix.symbol]
      }
      writer.write_bits(
        distance_payload.insert_extra_bits,
        distance_payload.insert_extra,
      )
      writer.write_bits(
        command.distance_prefix.insert_extra_bits,
        command.distance_prefix.insert_extra,
      )
      dist_idx += 1
    }
  }
  Some(writer)
}

///|
fn brotli_write_split_lz77_metablock(
  data : FixedArray[Byte],
  commands : Array[BrotliEncodeCommand],
  split : Int32,
  is_last : Bool,
) -> BrotliBitWriter? raise @common.FbrError {
  if split <= 0 {
    return None
  }
  brotli_write_block_split_lz77_metablock(data, commands, split, 0, 0, is_last)
}

///|
fn brotli_write_command_split_lz77_metablock(
  data : FixedArray[Byte],
  commands : Array[BrotliEncodeCommand],
  split : Int32,
  is_last : Bool,
) -> BrotliBitWriter? raise @common.FbrError {
  if split <= 0 {
    return None
  }
  brotli_write_block_split_lz77_metablock(data, commands, 0, split, 0, is_last)
}

///|
fn brotli_write_literal_command_split_lz77_metablock(
  data : FixedArray[Byte],
  commands : Array[BrotliEncodeCommand],
  literal_split : Int32,
  command_split : Int32,
  is_last : Bool,
) -> BrotliBitWriter? raise @common.FbrError {
  if literal_split <= 0 || command_split <= 0 {
    return None
  }
  brotli_write_block_split_lz77_metablock(
    data, commands, literal_split, command_split, 0, is_last,
  )
}

///|
fn brotli_write_distance_split_lz77_metablock(
  data : FixedArray[Byte],
  commands : Array[BrotliEncodeCommand],
  split : Int32,
  is_last : Bool,
) -> BrotliBitWriter? raise @common.FbrError {
  if split <= 0 {
    return None
  }
  brotli_write_block_split_lz77_metablock(data, commands, 0, 0, split, is_last)
}

///|
fn brotli_write_literal_distance_split_lz77_metablock(
  data : FixedArray[Byte],
  commands : Array[BrotliEncodeCommand],
  literal_split : Int32,
  distance_split : Int32,
  is_last : Bool,
) -> BrotliBitWriter? raise @common.FbrError {
  if literal_split <= 0 || distance_split <= 0 {
    return None
  }
  brotli_write_block_split_lz77_metablock(
    data, commands, literal_split, 0, distance_split, is_last,
  )
}

///|
fn brotli_write_command_distance_split_lz77_metablock(
  data : FixedArray[Byte],
  commands : Array[BrotliEncodeCommand],
  command_split : Int32,
  distance_split : Int32,
  is_last : Bool,
) -> BrotliBitWriter? raise @common.FbrError {
  if command_split <= 0 || distance_split <= 0 {
    return None
  }
  brotli_write_block_split_lz77_metablock(
    data, commands, 0, command_split, distance_split, is_last,
  )
}

///|
/// Unified UTF-8 context-modeled LZ77 meta-block emitter for `num_trees`
/// literal Huffman trees (`2`, `4`, `8`, or `16`).
fn brotli_emit_utf8_context_lz77_metablock(
  data : FixedArray[Byte],
  commands : Array[BrotliEncodeCommand],
  is_last : Bool,
  num_trees : Int32,
  lut : Bytes,
  literal_specs : Array[BrotliHuffmanSpec],
  literal_trees : FixedArray[Byte],
) -> BrotliBitWriter raise @common.FbrError {
  let cmd_alpha = @brotli.brotli_num_command_symbols
  let dist_alpha = @brotli.brotli_distance_alphabet_size(0, 0, 24)
  let command_symbols = FixedArray::make(cmd_alpha, 0)
  let distance_symbols = FixedArray::make(dist_alpha, 0)
  let command_frequencies = FixedArray::make(cmd_alpha, 0)
  let distance_frequencies = FixedArray::make(dist_alpha, 0)
  let mut command_count = 0
  let mut distance_count = 0
  for i in 0..<commands.length() {
    let command = commands[i]
    command_count = brotli_record_symbol(
      command_symbols,
      command_frequencies,
      command_count,
      command.command.symbol,
    )
    if brotli_command_uses_distance_symbol(command) {
      distance_count = brotli_record_symbol(
        distance_symbols,
        distance_frequencies,
        distance_count,
        command.distance_prefix.symbol,
      )
    }
  }
  if distance_count == 0 {
    distance_symbols[0] = 0
    distance_count = 1
  }
  let command_spec = brotli_make_weighted_huffman_spec(
    command_symbols, command_count, command_frequencies, cmd_alpha, cmd_alpha,
  )
  let distance_spec = brotli_make_weighted_huffman_spec(
    distance_symbols, distance_count, distance_frequencies, dist_alpha, dist_alpha,
  )
  let writer = BrotliBitWriter::new(
    256 + data.length() * 4 + commands.length() * 8,
  )
  brotli_write_metablock_header(writer, data.length(), is_last, false)
  writer.write_bits(1, 0) // one literal block type
  writer.write_bits(1, 0) // one command block type
  writer.write_bits(1, 0) // one distance block type
  writer.write_bits(6, 0) // NPOSTFIX = 0, NDIRECT = 0
  writer.write_bits(2, 2) // UTF-8 literal context mode
  brotli_write_utf8_context_map_with_lut(writer, num_trees, lut)
  writer.write_bits(1, 0) // distance context map has one tree
  for tree in 0..<num_trees {
    brotli_write_huffman_spec(writer, literal_specs[tree])
  }
  brotli_write_huffman_spec(writer, command_spec)
  brotli_write_huffman_spec(writer, distance_spec)
  let literal_payloads : Array[FixedArray[BrotliCommandPrefix]] = []
  for tree in 0..<num_trees {
    literal_payloads.push(brotli_huffman_payload_table(literal_specs[tree]))
  }
  let command_payloads = brotli_huffman_payload_table(command_spec)
  let distance_payloads = brotli_huffman_payload_table(distance_spec)
  for i in 0..<commands.length() {
    let command = commands[i]
    let command_payload = command_payloads[command.command.symbol]
    writer.write_bits(
      command_payload.insert_extra_bits,
      command_payload.insert_extra,
    )
    writer.write_bits(
      command.command.insert_extra_bits,
      command.command.insert_extra,
    )
    writer.write_bits(
      command.command.copy_extra_bits,
      command.command.copy_extra,
    )
    for j in 0..<command.insert_length {
      let position = command.insert_start + j
      let literal = data[position].to_int()
      let tree = literal_trees[position].to_int()
      let literal_payload = literal_payloads[tree][literal]
      writer.write_bits(
        literal_payload.insert_extra_bits,
        literal_payload.insert_extra,
      )
    }
    if brotli_command_uses_distance_symbol(command) {
      let distance_payload = distance_payloads[command.distance_prefix.symbol]
      writer.write_bits(
        distance_payload.insert_extra_bits,
        distance_payload.insert_extra,
      )
      writer.write_bits(
        command.distance_prefix.insert_extra_bits,
        command.distance_prefix.insert_extra,
      )
    }
  }
  writer
}

///|
fn brotli_write_utf8_context_lz77_metablock(
  data : FixedArray[Byte],
  commands : Array[BrotliEncodeCommand],
  is_last : Bool,
  initial_previous_byte_1 : Int32,
  initial_previous_byte_2 : Int32,
  num_trees : Int32,
  lut : Bytes,
) -> BrotliBitWriter? raise @common.FbrError {
  let (literal_sets, literal_frequencies, literal_trees) = match
    brotli_collect_command_literals_by_utf8_context(
      data, commands, initial_previous_byte_1, initial_previous_byte_2, num_trees,
      lut,
    ) {
    Some(result) => result
    None => return None
  }
  let literal_specs = brotli_build_context_literal_specs(
    literal_sets, literal_frequencies,
  )
  Some(
    brotli_emit_utf8_context_lz77_metablock(
      data, commands, is_last, num_trees, lut, literal_specs, literal_trees,
    ),
  )
}

///|
fn brotli_write_context_lz77_metablock(
  data : FixedArray[Byte],
  commands : Array[BrotliEncodeCommand],
  is_last : Bool,
  initial_previous_byte_1 : Int32,
  initial_previous_byte_2 : Int32,
) -> BrotliBitWriter? raise @common.FbrError {
  brotli_write_utf8_context_lz77_metablock(
    data, commands, is_last, initial_previous_byte_1, initial_previous_byte_2, 2,
    brotli_utf8_context_lut2,
  )
}

///|
fn brotli_write_context4_lz77_metablock(
  data : FixedArray[Byte],
  commands : Array[BrotliEncodeCommand],
  is_last : Bool,
  initial_previous_byte_1 : Int32,
  initial_previous_byte_2 : Int32,
) -> BrotliBitWriter? raise @common.FbrError {
  brotli_write_utf8_context_lz77_metablock(
    data, commands, is_last, initial_previous_byte_1, initial_previous_byte_2, 4,
    brotli_utf8_context_lut4,
  )
}

///|
fn brotli_write_context8_lz77_metablock_if_beneficial(
  data : FixedArray[Byte],
  commands : Array[BrotliEncodeCommand],
  is_last : Bool,
  initial_previous_byte_1 : Int32,
  initial_previous_byte_2 : Int32,
  min_saving : Int32,
) -> BrotliContextCandidate? raise @common.FbrError {
  let (literal_sets, literal_frequencies, literal_trees) = match
    brotli_collect_command_literals_by_utf8_context(
      data, commands, initial_previous_byte_1, initial_previous_byte_2, 8, brotli_utf8_context_lut8,
    ) {
    Some(result) => result
    None => return None
  }
  let literal_specs = brotli_build_context_literal_specs(
    literal_sets, literal_frequencies,
  )
  let (saving, single_bits) = brotli_context_specs_cost_and_single(
    literal_specs, literal_frequencies, brotli_context8_map_est_bits,
  )
  if saving <= min_saving {
    return None
  }
  let writer = brotli_emit_utf8_context_lz77_metablock(
    data, commands, is_last, 8, brotli_utf8_context_lut8, literal_specs, literal_trees,
  )
  Some({ writer, saving, single_bits, })
}

///|
fn brotli_write_context8_lz77_metablock(
  data : FixedArray[Byte],
  commands : Array[BrotliEncodeCommand],
  is_last : Bool,
  initial_previous_byte_1 : Int32,
  initial_previous_byte_2 : Int32,
) -> BrotliBitWriter? raise @common.FbrError {
  brotli_write_utf8_context_lz77_metablock(
    data, commands, is_last, initial_previous_byte_1, initial_previous_byte_2, 8,
    brotli_utf8_context_lut8,
  )
}

///|
fn brotli_write_context16_lz77_metablock_if_beneficial(
  data : FixedArray[Byte],
  commands : Array[BrotliEncodeCommand],
  is_last : Bool,
  initial_previous_byte_1 : Int32,
  initial_previous_byte_2 : Int32,
  min_saving : Int32,
  known_single_bits? : Int32,
) -> BrotliBitWriter? raise @common.FbrError {
  let (literal_sets, literal_frequencies, literal_trees) = match
    brotli_collect_command_literals_by_utf8_context(
      data, commands, initial_previous_byte_1, initial_previous_byte_2, 16, brotli_utf8_context_lut16,
    ) {
    Some(result) => result
    None => return None
  }
  let literal_specs = brotli_build_context_literal_specs(
    literal_sets, literal_frequencies,
  )
  let saving = match known_single_bits {
    Some(single_bits) =>
      single_bits -
      brotli_context_specs_total_bits(
        literal_specs, literal_frequencies, brotli_context16_map_est_bits,
      )
    None => {
      let (s, _) = brotli_context_specs_cost_and_single(
        literal_specs, literal_frequencies, brotli_context16_map_est_bits,
      )
      s
    }
  }
  if saving <= min_saving {
    return None
  }
  Some(
    brotli_emit_utf8_context_lz77_metablock(
      data, commands, is_last, 16, brotli_utf8_context_lut16, literal_specs, literal_trees,
    ),
  )
}

///|
fn brotli_write_context16_lz77_metablock(
  data : FixedArray[Byte],
  commands : Array[BrotliEncodeCommand],
  is_last : Bool,
  initial_previous_byte_1 : Int32,
  initial_previous_byte_2 : Int32,
) -> BrotliBitWriter? raise @common.FbrError {
  brotli_write_utf8_context_lz77_metablock(
    data, commands, is_last, initial_previous_byte_1, initial_previous_byte_2, 16,
    brotli_utf8_context_lut16,
  )
}
