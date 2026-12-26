///|
fn brotli_build_simple_lz77_commands(
  data : FixedArray[Byte],
  hash_config : BrotliHashConfig,
) -> Array[BrotliEncodeCommand]? {
  let distance_cache : FixedArray[Int32] = [4, 11, 15, 16]
  brotli_build_simple_lz77_commands_with_distance_cache(
    data, hash_config, distance_cache,
  )
}

///|
fn brotli_build_simple_lz77_commands_with_previous(
  data : FixedArray[Byte],
  hash_config : BrotliHashConfig,
  previous : FixedArray[Int32],
) -> Array[BrotliEncodeCommand]? {
  if data.length() < 8 ||
    data.length() > brotli_hash_max_input_length(hash_config) ||
    previous.length() != data.length() {
    return None
  }
  if !brotli_has_compressible_match_density(data, hash_config) {
    return None
  }
  let distance_cache : FixedArray[Int32] = [4, 11, 15, 16]
  brotli_build_simple_lz77_commands_with_distance_cache_and_previous(
    data, hash_config, distance_cache, previous,
  )
}

///|
fn brotli_build_simple_lz77_command_candidate(
  data : FixedArray[Byte],
  hash_config : BrotliHashConfig,
  distance_cache : FixedArray[Int32],
) -> BrotliCommandCandidate? {
  // Every exact-costed chunk candidate must start from the decoder state that
  // exists before this meta-block. Only the winner's terminal cache is later
  // committed to the outer stream.
  let chunk_cache = brotli_copy_distance_cache(distance_cache)
  match
    brotli_build_simple_lz77_commands_with_distance_cache(
      data, hash_config, chunk_cache,
    ) {
    Some(commands) => Some({ commands, distance_cache: chunk_cache, })
    None => None
  }
}

///|
fn brotli_build_simple_lz77_command_candidate_with_previous(
  data : FixedArray[Byte],
  hash_config : BrotliHashConfig,
  distance_cache : FixedArray[Int32],
  previous : FixedArray[Int32],
) -> BrotliCommandCandidate? {
  if data.length() < 8 ||
    data.length() > brotli_hash_max_input_length(hash_config) ||
    previous.length() != data.length() {
    return None
  }
  if !brotli_has_compressible_match_density(data, hash_config) {
    return None
  }
  let chunk_cache = brotli_copy_distance_cache(distance_cache)
  match
    brotli_build_simple_lz77_commands_with_distance_cache_and_previous(
      data, hash_config, chunk_cache, previous,
    ) {
    Some(commands) => Some({ commands, distance_cache: chunk_cache, })
    None => None
  }
}

///|
fn brotli_wrap_command_candidate(
  commands : Array[BrotliEncodeCommand]?,
  distance_cache : FixedArray[Int32],
) -> BrotliCommandCandidate? {
  match commands {
    Some(commands) =>
      Some({
        commands,
        distance_cache: brotli_copy_distance_cache(distance_cache),
      })
    None => None
  }
}

///|
fn brotli_build_simple_lz77_commands_with_distance_cache(
  data : FixedArray[Byte],
  hash_config : BrotliHashConfig,
  distance_cache : FixedArray[Int32],
) -> Array[BrotliEncodeCommand]? {
  if data.length() < 8 ||
    data.length() > brotli_hash_max_input_length(hash_config) {
    return None
  }
  if !brotli_has_compressible_match_density(data, hash_config) {
    return None
  }
  let previous = brotli_previous_match_positions(data, hash_config)
  brotli_build_simple_lz77_commands_with_distance_cache_and_previous(
    data, hash_config, distance_cache, previous,
  )
}

///|
fn brotli_build_simple_lz77_commands_with_distance_cache_and_previous(
  data : FixedArray[Byte],
  hash_config : BrotliHashConfig,
  distance_cache : FixedArray[Int32],
  previous : FixedArray[Int32],
) -> Array[BrotliEncodeCommand]? {
  if data.length() < 8 ||
    data.length() > brotli_hash_max_input_length(hash_config) ||
    previous.length() != data.length() {
    return None
  }
  let commands : Array[BrotliEncodeCommand] = []
  let max_commands = brotli_effective_max_commands(hash_config, data.length())
  let mut literal_start = 0
  let mut position = 0
  // Lazy-match carry-forward: when the lookahead defers to `position + skip`,
  // no command is emitted before we resume there, so `distance_cache` is
  // unchanged and the match `brotli_longest_previous_hash_match_with_cache`
  // already computed for that position is exactly what a fresh search would
  // return. Carry it forward instead of re-searching the deferred position.
  let mut have_carried = false
  let mut carried_length = 0
  let mut carried_distance = 0
  while position < data.length() {
    let (match_length, distance) = if have_carried {
      have_carried = false
      (carried_length, carried_distance)
    } else {
      brotli_longest_previous_hash_match_with_cache(
        data, previous, position, hash_config, distance_cache,
      )
    }
    if match_length >= hash_config.min_match_length {
      let lookahead = hash_config.lazy_lookahead
      if lookahead > 0 {
        let mut k = 1
        let mut skip = 0
        let mut skip_length = 0
        let mut skip_distance = 0
        while k <= lookahead && position + k < data.length() {
          let (next_length, next_distance) = brotli_longest_previous_hash_match_with_cache(
            data,
            previous,
            position + k,
            hash_config,
            distance_cache,
          )
          if next_length > match_length {
            skip = k
            skip_length = next_length
            skip_distance = next_distance
            break
          }
          k += 1
        }
        if skip > 0 {
          position += skip
          carried_length = skip_length
          carried_distance = skip_distance
          have_carried = true
          continue
        }
      }
      let insert_length = position - literal_start
      let distance_code = brotli_compute_distance_code(
        distance, position, distance_cache,
      )
      let mut emitted_distance_code = distance_code
      let command = match
        brotli_try_make_encode_command_with_distance_code(
          literal_start, insert_length, match_length, distance, distance_code,
        ) {
        Some(command) => command
        None =>
          match
            brotli_try_make_encode_command_with_distance_mode(
              literal_start, insert_length, match_length, distance, true, true,
            ) {
            Some(command) => {
              // The implicit distance-0 command family cannot represent every
              // insert/copy length. When we fall back to an explicit distance
              // symbol, advance the cache as the decoder will see it.
              emitted_distance_code = command.distance_prefix.symbol
              command
            }
            None => return None
          }
      }
      commands.push(command)
      brotli_update_distance_cache(
        distance_cache, distance, emitted_distance_code,
      )
      if commands.length() > max_commands {
        return None
      }
      position += match_length
      literal_start = position
    } else {
      position += hash_config.scan_step
    }
  }
  if literal_start < data.length() {
    match
      brotli_try_optional(() => {
        brotli_make_encode_command(
          literal_start,
          data.length() - literal_start,
          0,
          0,
          false,
        )
      }) {
      Some(command) => commands.push(command)
      None => return None
    }
  }
  if commands.length() == 0 {
    return None
  }
  let copy_bytes = brotli_commands_copy_bytes(commands)
  if copy_bytes * 100 < data.length() * hash_config.min_copy_ratio_percent {
    return None
  }
  let max_distance_symbols = @brotli.brotli_distance_alphabet_size(0, 0, 24)
  let mut has_copy = false
  for i in 0..<commands.length() {
    let cmd_symbol = commands[i].command.symbol
    if cmd_symbol < 0 || cmd_symbol >= @brotli.brotli_num_command_symbols {
      return None
    }
    if commands[i].has_copy {
      has_copy = true
      if brotli_command_uses_distance_symbol(commands[i]) {
        let dist_symbol = commands[i].distance_prefix.symbol
        if dist_symbol < 0 || dist_symbol >= max_distance_symbols {
          return None
        }
      }
    }
  }
  if !has_copy {
    return None
  }
  Some(commands)
}
