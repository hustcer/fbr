///|
priv struct BrotliBoundedShortestPathCostModel {
  literal_bits : FixedArray[Int32]
  distance_bits : FixedArray[Int32]
}

///|
fn brotli_bounded_shortest_path_bits_from_frequencies(
  frequencies : FixedArray[Int32],
  default_bits : Int32,
) -> FixedArray[Int32] {
  let bits = FixedArray::make(frequencies.length(), default_bits)
  let mut nonzero = 0
  let mut only_symbol = 0
  for i in 0..<frequencies.length() {
    if frequencies[i] > 0 {
      nonzero += 1
      only_symbol = i
    }
  }
  if nonzero == 0 {
    return bits
  }
  if nonzero == 1 {
    bits[only_symbol] = 0
    return bits
  }
  let (lengths, _) = h_tree(frequencies, @brotli.brotli_huffman_max_code_length)
  if lengths.length() == 0 {
    return bits
  }
  for i in 0..<lengths.length() {
    if lengths[i].to_int() > 0 {
      bits[i] = lengths[i].to_int()
    }
  }
  bits
}

///|
fn brotli_bounded_shortest_path_default_cost_model() -> BrotliBoundedShortestPathCostModel {
  {
    literal_bits: FixedArray::make(@brotli.brotli_num_literal_symbols, 8),
    distance_bits: FixedArray::make(
      @brotli.brotli_distance_alphabet_size(0, 0, 24),
      6,
    ),
  }
}

///|
fn brotli_bounded_shortest_path_cost_model_from_commands(
  data : FixedArray[Byte],
  commands : Array[BrotliEncodeCommand],
) -> BrotliBoundedShortestPathCostModel {
  let literal_frequencies = FixedArray::make(
    @brotli.brotli_num_literal_symbols, 0,
  )
  let distance_frequencies = FixedArray::make(
    @brotli.brotli_distance_alphabet_size(0, 0, 24),
    0,
  )
  for i in 0..<commands.length() {
    let command = commands[i]
    for j in 0..<command.insert_length {
      literal_frequencies[data[command.insert_start + j].to_int()] += 1
    }
    if brotli_command_uses_distance_symbol(command) {
      distance_frequencies[command.distance_prefix.symbol] += 1
    }
  }
  {
    literal_bits: brotli_bounded_shortest_path_bits_from_frequencies(
      literal_frequencies, 8,
    ),
    distance_bits: brotli_bounded_shortest_path_bits_from_frequencies(
      distance_frequencies, 6,
    ),
  }
}

///|
fn brotli_bounded_shortest_path_cost_model(
  data : FixedArray[Byte],
  config : BrotliHashConfig,
  distance_cache : FixedArray[Int32],
) -> BrotliBoundedShortestPathCostModel {
  let greedy_cache = brotli_copy_distance_cache(distance_cache)
  match
    brotli_build_simple_lz77_commands_with_distance_cache(
      data, config, greedy_cache,
    ) {
    Some(commands) =>
      brotli_bounded_shortest_path_cost_model_from_commands(data, commands)
    None => brotli_bounded_shortest_path_default_cost_model()
  }
}

///|
fn brotli_bounded_shortest_path_copy_cost(
  length : Int32,
  distance : Int32,
  position : Int32,
  distance_cache : FixedArray[Int32],
  model : BrotliBoundedShortestPathCostModel,
) -> Int32 {
  // This is a parser heuristic, not the final cost. The chosen command list is
  // still written and compared by the exact meta-block writer before use.
  let distance_code = brotli_compute_distance_code(
    distance, position, distance_cache,
  )
  let distance_bits = if distance_code == 0 {
    0
  } else {
    try brotli_distance_prefix_for_code(distance_code) catch {
      _ => 24
    } noraise {
      prefix => model.distance_bits[prefix.symbol] + prefix.insert_extra_bits
    }
  }
  let length_extra_bits = match length {
    0..<=10 => 0
    11..<=14 => 1
    15..<=18 => 2
    19..<=26 => 3
    27..<=38 => 4
    39..<=54 => 5
    55..<=70 => 6
    71..<=102 => 7
    103..<=134 => 8
    135..<=198 => 9
    199..<=326 => 10
    327..<=582 => 11
    583..<=1094 => 12
    1095..<=2118 => 13
    _ => 14
  }
  8 + length_extra_bits + distance_bits
}

///|
fn brotli_bounded_shortest_path_config(
  config : BrotliHashConfig,
) -> BrotliHashConfig {
  {
    table_size: config.table_size,
    table_mask: config.table_mask,
    hash_bytes: config.hash_bytes,
    max_match_checks: if config.max_match_checks > 32 {
      32
    } else {
      config.max_match_checks
    },
    max_match_length: if config.max_match_length > 4096 {
      4096
    } else {
      config.max_match_length
    },
    min_match_length: config.min_match_length,
    max_backward_distance: config.max_backward_distance,
    max_distance_cache_codes: config.max_distance_cache_codes,
    lazy_lookahead: 0,
    scan_step: 1,
    // The DP is q11-only and the standard/chunked paths both cap a chunk at
    // 1 MiB, so this budget lets every q11 chunk qualify. Below it, q11 would
    // silently fall back to the greedy path and emit byte-identical output to
    // q10 for every input between 128 KiB and 1 MiB.
    max_commands: 1048576,
    scale_commands_by_mib: false,
    max_input_length: 1048576,
    min_copy_ratio_percent: 8,
    require_dense_match_density: false,
    density_sample_step: config.density_sample_step,
    density_required_numerator: config.density_required_numerator,
    density_required_denominator: config.density_required_denominator,
  }
}

///|
let brotli_bounded_shortest_path_beam_width = 1

///|
fn brotli_bounded_shortest_path_state_index(
  position : Int32,
  slot : Int32,
) -> Int32 {
  position * brotli_bounded_shortest_path_beam_width + slot
}

///|
fn brotli_bounded_shortest_path_store_state(
  costs : FixedArray[Int32],
  state_cache0 : FixedArray[Int32],
  state_cache1 : FixedArray[Int32],
  state_cache2 : FixedArray[Int32],
  state_cache3 : FixedArray[Int32],
  previous_position : FixedArray[Int32],
  previous_slot : FixedArray[Int32],
  choice_copy_length : FixedArray[Int32],
  choice_copy_distance : FixedArray[Int32],
  choice_copy_output_length : FixedArray[Int32],
  index : Int32,
  cost : Int32,
  cache : FixedArray[Int32],
  from_position : Int32,
  from_slot : Int32,
  copy_length : Int32,
  copy_distance : Int32,
  copy_output_length : Int32,
) -> Unit {
  costs[index] = cost
  state_cache0[index] = cache[0]
  state_cache1[index] = cache[1]
  state_cache2[index] = cache[2]
  state_cache3[index] = cache[3]
  previous_position[index] = from_position
  previous_slot[index] = from_slot
  choice_copy_length[index] = copy_length
  choice_copy_distance[index] = copy_distance
  choice_copy_output_length[index] = copy_output_length
}

///|
fn brotli_bounded_shortest_path_offer_state(
  costs : FixedArray[Int32],
  state_cache0 : FixedArray[Int32],
  state_cache1 : FixedArray[Int32],
  state_cache2 : FixedArray[Int32],
  state_cache3 : FixedArray[Int32],
  previous_position : FixedArray[Int32],
  previous_slot : FixedArray[Int32],
  choice_copy_length : FixedArray[Int32],
  choice_copy_distance : FixedArray[Int32],
  choice_copy_output_length : FixedArray[Int32],
  position : Int32,
  cost : Int32,
  cache : FixedArray[Int32],
  from_position : Int32,
  from_slot : Int32,
  copy_length : Int32,
  copy_distance : Int32,
  copy_output_length : Int32,
) -> Unit {
  let first = brotli_bounded_shortest_path_state_index(position, 0)
  if brotli_bounded_shortest_path_beam_width >= 2 {
    let second = brotli_bounded_shortest_path_state_index(position, 1)
    if cost < costs[first] {
      costs[second] = costs[first]
      state_cache0[second] = state_cache0[first]
      state_cache1[second] = state_cache1[first]
      state_cache2[second] = state_cache2[first]
      state_cache3[second] = state_cache3[first]
      previous_position[second] = previous_position[first]
      previous_slot[second] = previous_slot[first]
      choice_copy_length[second] = choice_copy_length[first]
      choice_copy_distance[second] = choice_copy_distance[first]
      choice_copy_output_length[second] = choice_copy_output_length[first]
      brotli_bounded_shortest_path_store_state(
        costs, state_cache0, state_cache1, state_cache2, state_cache3, previous_position,
        previous_slot, choice_copy_length, choice_copy_distance, choice_copy_output_length,
        first, cost, cache, from_position, from_slot, copy_length, copy_distance,
        copy_output_length,
      )
    } else if cost < costs[second] {
      brotli_bounded_shortest_path_store_state(
        costs, state_cache0, state_cache1, state_cache2, state_cache3, previous_position,
        previous_slot, choice_copy_length, choice_copy_distance, choice_copy_output_length,
        second, cost, cache, from_position, from_slot, copy_length, copy_distance,
        copy_output_length,
      )
    }
  } else if cost < costs[first] {
    brotli_bounded_shortest_path_store_state(
      costs, state_cache0, state_cache1, state_cache2, state_cache3, previous_position,
      previous_slot, choice_copy_length, choice_copy_distance, choice_copy_output_length,
      first, cost, cache, from_position, from_slot, copy_length, copy_distance, copy_output_length,
    )
  }
}

///|
fn brotli_bounded_shortest_path_offer_matches(
  match_lengths : ArrayView[Int32],
  match_distances : ArrayView[Int32],
  len : Int32,
  position : Int32,
  slot : Int32,
  base_cost : Int32,
  current_cache : FixedArray[Int32],
  config : BrotliHashConfig,
  cost_model : BrotliBoundedShortestPathCostModel,
  costs : FixedArray[Int32],
  state_cache0 : FixedArray[Int32],
  state_cache1 : FixedArray[Int32],
  state_cache2 : FixedArray[Int32],
  state_cache3 : FixedArray[Int32],
  previous_position : FixedArray[Int32],
  previous_slot : FixedArray[Int32],
  choice_copy_length : FixedArray[Int32],
  choice_copy_distance : FixedArray[Int32],
  choice_copy_output_length : FixedArray[Int32],
  next_cache : FixedArray[Int32],
) -> Unit {
  for match_index in 0..<match_lengths.length() {
    let match_length = match_lengths[match_index]
    let match_distance = match_distances[match_index]
    if match_length < config.min_match_length {
      continue
    }
    // Keep the DP bounded: several previous matches per position, and only two
    // representative copy lengths per match (shortest legal and the full
    // match). This grows the P4 candidate graph without taking on full Zopfli
    // search cost. The lengths are selected inline (no per-match allocation)
    // and `next_cache` is a single reused buffer (offer_state copies its
    // values). The half-length midpoint was dropped after measuring a
    // negligible ratio change for a real speed gain.
    for i in 0..<2 {
      let copy_length = match i {
        0 => config.min_match_length
        _ => match_length
      }
      if copy_length < config.min_match_length ||
        copy_length > match_length ||
        position + copy_length > len {
        continue
      }
      let end = position + copy_length
      let copy_cost = base_cost +
        brotli_bounded_shortest_path_copy_cost(
          copy_length, match_distance, position, current_cache, cost_model,
        )
      next_cache[0] = current_cache[0]
      next_cache[1] = current_cache[1]
      next_cache[2] = current_cache[2]
      next_cache[3] = current_cache[3]
      let distance_code = brotli_compute_distance_code(
        match_distance, position, next_cache,
      )
      brotli_update_distance_cache(next_cache, match_distance, distance_code)
      brotli_bounded_shortest_path_offer_state(
        costs, state_cache0, state_cache1, state_cache2, state_cache3, previous_position,
        previous_slot, choice_copy_length, choice_copy_distance, choice_copy_output_length,
        end, copy_cost, next_cache, position, slot, copy_length, match_distance,
        0,
      )
    }
  }
}

///|
fn brotli_build_bounded_shortest_path_command_candidate(
  data : FixedArray[Byte],
  hash_config : BrotliHashConfig,
  base_offset : Int32,
  window_bits : Int32,
  distance_cache : FixedArray[Int32],
) -> BrotliCommandCandidate? {
  let config = brotli_bounded_shortest_path_config(hash_config)
  if data.length() < config.min_match_length ||
    data.length() > config.max_input_length {
    return None
  }
  let len = data.length()
  let previous = brotli_previous_match_positions(data, config)
  let suffix_matches = brotli_bounded_suffix_tree_match_table(data, config)
  let index = brotli_mixed_dictionary_encode_index_min8()
  let cost_model = brotli_bounded_shortest_path_cost_model(
    data, config, distance_cache,
  )
  let unreachable_cost = len * 16 + 1_000_000
  let state_count = (len + 1) * brotli_bounded_shortest_path_beam_width
  let costs = FixedArray::make(state_count, unreachable_cost)
  let state_cache0 = FixedArray::make(state_count, distance_cache[0])
  let state_cache1 = FixedArray::make(state_count, distance_cache[1])
  let state_cache2 = FixedArray::make(state_count, distance_cache[2])
  let state_cache3 = FixedArray::make(state_count, distance_cache[3])
  let previous_position = FixedArray::make(state_count, -1)
  let previous_slot = FixedArray::make(state_count, -1)
  let choice_copy_length = FixedArray::make(state_count, 0)
  let choice_copy_distance = FixedArray::make(state_count, 0)
  let choice_copy_output_length = FixedArray::make(state_count, 0)
  costs[brotli_bounded_shortest_path_state_index(0, 0)] = 0
  // Reused per-state distance-cache scratch buffer: overwritten at the start of
  // every (position, slot) iteration and only ever read or value-copied by the
  // offer helpers, so a single allocation replaces one per state.
  let current_cache : FixedArray[Int32] = FixedArray::make(4, 0)
  // `next_cache` is the same idea one level down: `offer_matches` fills it per
  // candidate and `offer_state` copies its values out.
  let next_cache : FixedArray[Int32] = FixedArray::make(4, 0)
  // Hash-chain candidates are collected into one reusable pair of flat buffers
  // (cleared per position) instead of a fresh array of candidate structs.
  let match_lengths : Array[Int32] = []
  let match_distances : Array[Int32] = []
  for position in 0..<len {
    for slot in 0..<brotli_bounded_shortest_path_beam_width {
      let state_index = brotli_bounded_shortest_path_state_index(position, slot)
      let base_cost = costs[state_index]
      if base_cost >= unreachable_cost {
        continue
      }
      current_cache[0] = state_cache0[state_index]
      current_cache[1] = state_cache1[state_index]
      current_cache[2] = state_cache2[state_index]
      current_cache[3] = state_cache3[state_index]
      brotli_bounded_shortest_path_offer_state(
        costs,
        state_cache0,
        state_cache1,
        state_cache2,
        state_cache3,
        previous_position,
        previous_slot,
        choice_copy_length,
        choice_copy_distance,
        choice_copy_output_length,
        position + 1,
        base_cost + cost_model.literal_bits[data[position].to_int()],
        current_cache,
        position,
        slot,
        0,
        0,
        0,
      )
      match_lengths.clear()
      match_distances.clear()
      brotli_bounded_previous_hash_matches_flat(
        data, previous, position, config, current_cache, match_lengths, match_distances,
      )
      brotli_bounded_shortest_path_offer_matches(
        match_lengths[:],
        match_distances[:],
        len,
        position,
        slot,
        base_cost,
        current_cache,
        config,
        cost_model,
        costs,
        state_cache0,
        state_cache1,
        state_cache2,
        state_cache3,
        previous_position,
        previous_slot,
        choice_copy_length,
        choice_copy_distance,
        choice_copy_output_length,
        next_cache,
      )
      let suffix_from = suffix_matches.offsets[position]
      let suffix_to = suffix_matches.offsets[position + 1]
      brotli_bounded_shortest_path_offer_matches(
        suffix_matches.lengths[suffix_from:suffix_to],
        suffix_matches.distances[suffix_from:suffix_to],
        len,
        position,
        slot,
        base_cost,
        current_cache,
        config,
        cost_model,
        costs,
        state_cache0,
        state_cache1,
        state_cache2,
        state_cache3,
        previous_position,
        previous_slot,
        choice_copy_length,
        choice_copy_distance,
        choice_copy_output_length,
        next_cache,
      )
      let is_word_start = brotli_dictionary_word_byte(data[position]) &&
        (position == 0 || !brotli_dictionary_word_byte(data[position - 1]))
      if is_word_start {
        match
          brotli_find_identity_dictionary_match(
            index,
            data,
            position,
            base_offset + position,
            window_bits,
          ) {
          Some((word_length, output_length, dictionary_distance)) =>
            if position + output_length <= len {
              let copy_cost = base_cost +
                brotli_bounded_shortest_path_copy_cost(
                  word_length, dictionary_distance, position, current_cache, cost_model,
                )
              brotli_bounded_shortest_path_offer_state(
                costs,
                state_cache0,
                state_cache1,
                state_cache2,
                state_cache3,
                previous_position,
                previous_slot,
                choice_copy_length,
                choice_copy_distance,
                choice_copy_output_length,
                position + output_length,
                copy_cost,
                current_cache,
                position,
                slot,
                word_length,
                dictionary_distance,
                output_length,
              )
            }
          None => ()
        }
      }
    }
  }
  let mut terminal_slot = 0
  if brotli_bounded_shortest_path_beam_width >= 2 {
    let terminal0 = brotli_bounded_shortest_path_state_index(len, 0)
    let terminal1 = brotli_bounded_shortest_path_state_index(len, 1)
    if costs[terminal1] < costs[terminal0] {
      terminal_slot = 1
    }
  }
  let terminal_index = brotli_bounded_shortest_path_state_index(
    len, terminal_slot,
  )
  if costs[terminal_index] >= unreachable_cost {
    return None
  }
  let segment_starts : Array[Int32] = []
  let segment_lengths : Array[Int32] = []
  let segment_distances : Array[Int32] = []
  let segment_output_lengths : Array[Int32] = []
  let mut position = len
  let mut slot = terminal_slot
  while position > 0 {
    let state_index = brotli_bounded_shortest_path_state_index(position, slot)
    let copy_length = choice_copy_length[state_index]
    let from_position = previous_position[state_index]
    let from_slot = previous_slot[state_index]
    if from_position < 0 || from_slot < 0 {
      return None
    }
    if copy_length > 0 {
      let start = from_position
      segment_starts.push(start)
      segment_lengths.push(copy_length)
      segment_distances.push(choice_copy_distance[state_index])
      segment_output_lengths.push(choice_copy_output_length[state_index])
    }
    position = from_position
    slot = from_slot
  }
  if segment_lengths.length() == 0 ||
    segment_lengths.length() > config.max_commands {
    return None
  }
  let commands : Array[BrotliEncodeCommand] = []
  let candidate_cache = brotli_copy_distance_cache(distance_cache)
  let mut literal_start = 0
  let mut copy_bytes = 0
  let mut index = segment_lengths.length()
  while index > 0 {
    index -= 1
    let copy_start = segment_starts[index]
    let copy_length = segment_lengths[index]
    let distance = segment_distances[index]
    let copy_output_length = segment_output_lengths[index]
    let insert_length = copy_start - literal_start
    let output_length = if copy_output_length > 0 {
      copy_output_length
    } else {
      copy_length
    }
    let command = if copy_output_length > 0 {
      match
        brotli_try_optional(() => {
          brotli_make_dictionary_encode_command(
            literal_start, insert_length, copy_length, output_length, distance,
          )
        }) {
        Some(cmd) => cmd
        None => return None
      }
    } else {
      let distance_code = brotli_compute_distance_code(
        distance, copy_start, candidate_cache,
      )
      let mut emitted_distance_code = distance_code
      let cmd = match
        brotli_try_make_encode_command_with_distance_code(
          literal_start, insert_length, copy_length, distance, distance_code,
        ) {
        Some(command) => command
        None =>
          match
            brotli_try_make_encode_command_with_distance_mode(
              literal_start, insert_length, copy_length, distance, true, true,
            ) {
            Some(command) => {
              emitted_distance_code = command.distance_prefix.symbol
              command
            }
            None => return None
          }
      }
      brotli_update_distance_cache(
        candidate_cache, distance, emitted_distance_code,
      )
      cmd
    }
    commands.push(command)
    copy_bytes += output_length
    literal_start = copy_start + output_length
  }
  if literal_start < len {
    match
      brotli_try_optional(() => {
        brotli_make_encode_command(
          literal_start,
          len - literal_start,
          0,
          0,
          false,
        )
      }) {
      Some(command) => commands.push(command)
      None => return None
    }
  }
  if copy_bytes * 100 < len * config.min_copy_ratio_percent {
    return None
  }
  Some({ commands, distance_cache: candidate_cache, })
}
