///|
priv struct BrotliCompressedChunk {
  writer : BrotliBitWriter
  distance_cache : FixedArray[Int32]
}

///|
fn brotli_use_context16_first_low_quality_candidate(
  quality : Int32,
  data_length : Int32,
) -> Bool {
  (quality == 2 && data_length >= 8192) ||
  (quality < 2 && data_length >= 524288)
}

///|
fn brotli_use_context4_lz77_candidate(quality : Int32) -> Bool {
  quality < 3 || quality > 8
}

///|
fn brotli_use_context16_lz77_candidate(quality : Int32) -> Bool {
  quality < 3 || quality > 8
}

///|
fn brotli_use_command_distance_split_lz77_candidates(quality : Int32) -> Bool {
  quality > 8
}

///|
fn brotli_use_literal_split_lz77_candidate(quality : Int32) -> Bool {
  quality < 3 || quality > 8
}

///|
fn brotli_use_context8_first_lz77_candidate(
  quality : Int32,
  data_length : Int32,
) -> Bool {
  quality >= 3 && quality <= 11 && data_length >= 8192
}

///|
fn brotli_use_literal_only_lz77_candidate(
  quality : Int32,
  data_length : Int32,
) -> Bool {
  data_length < 8192 || quality < 3
}

///|
fn brotli_try_compressed_commands(
  data : FixedArray[Byte],
  commands : Array[BrotliEncodeCommand]?,
  is_last : Bool,
  best : BrotliBitWriter?,
  quality : Int32,
) -> BrotliBitWriter? raise @common.FbrError {
  match commands {
    Some(commands) => {
      let candidate = brotli_write_best_lz77_metablock(
        data, commands, is_last, quality, true, 0, 0,
      )
      match best {
        Some(best) =>
          if candidate.bit_pos < best.bit_pos {
            Some(candidate)
          } else {
            Some(best)
          }
        None => Some(candidate)
      }
    }
    None => best
  }
}

///|
fn brotli_try_compressed_command_candidate(
  data : FixedArray[Byte],
  candidate : BrotliCommandCandidate?,
  is_last : Bool,
  best : BrotliCompressedChunk?,
  quality : Int32,
  allow_contexts : Bool,
  initial_previous_byte_1 : Int32,
  initial_previous_byte_2 : Int32,
) -> BrotliCompressedChunk? raise @common.FbrError {
  match candidate {
    Some(candidate) => {
      let writer = brotli_write_best_lz77_metablock(
        data,
        candidate.commands,
        is_last,
        quality,
        allow_contexts,
        initial_previous_byte_1,
        initial_previous_byte_2,
      )
      match best {
        Some(best) =>
          if writer.bit_pos < best.writer.bit_pos {
            Some({ writer, distance_cache: candidate.distance_cache, })
          } else {
            Some(best)
          }
        None => Some({ writer, distance_cache: candidate.distance_cache, })
      }
    }
    None => best
  }
}

///|
fn brotli_try_split_literal_only_chunk(
  data : FixedArray[Byte],
  is_last : Bool,
  best : BrotliCompressedChunk?,
  distance_cache : FixedArray[Int32],
) -> BrotliCompressedChunk? raise @common.FbrError {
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
      Some(writer) =>
        match best {
          Some(current) =>
            if writer.bit_pos < current.writer.bit_pos {
              best = Some({
                writer,
                distance_cache: brotli_copy_distance_cache(distance_cache),
              })
            }
          None =>
            best = Some({
              writer,
              distance_cache: brotli_copy_distance_cache(distance_cache),
            })
        }
      None => ()
    }
  }
  best
}

///|
fn brotli_use_intermediate_lz77_candidate(_quality : Int32) -> Bool {
  true
}

///|
/// Deterministic single-tree bit-cost estimate for one LZ77 command
/// stream: Huffman code lengths built from the stream's own literal,
/// command, and distance histograms (integer `h_tree` lengths, no
/// floating point) plus every command's extra bits. Used to rank
/// same-source parse candidates so only the winner pays the exact
/// meta-block writer pass; the ranking tie goes to the earlier
/// candidate, matching the writer-order preference it replaces.
fn brotli_estimate_command_stream_bits(
  data : FixedArray[Byte],
  commands : Array[BrotliEncodeCommand],
) -> Int32 {
  let literal_frequencies = FixedArray::make(
    @brotli.brotli_num_literal_symbols, 0,
  )
  let command_frequencies = FixedArray::make(
    @brotli.brotli_num_command_symbols, 0,
  )
  let distance_frequencies = FixedArray::make(
    @brotli.brotli_distance_alphabet_size(0, 0, 24),
    0,
  )
  let mut extra_bits = 0
  for i in 0..<commands.length() {
    let command = commands[i]
    for j in 0..<command.insert_length {
      literal_frequencies[data[command.insert_start + j].to_int()] += 1
    }
    command_frequencies[command.command.symbol] += 1
    extra_bits += command.command.insert_extra_bits +
      command.command.copy_extra_bits
    if brotli_command_uses_distance_symbol(command) {
      distance_frequencies[command.distance_prefix.symbol] += 1
      extra_bits += command.distance_prefix.insert_extra_bits
    }
  }
  let literal_bits = brotli_bounded_shortest_path_bits_from_frequencies(
    literal_frequencies, 8,
  )
  let command_bits = brotli_bounded_shortest_path_bits_from_frequencies(
    command_frequencies, 8,
  )
  let distance_bits = brotli_bounded_shortest_path_bits_from_frequencies(
    distance_frequencies, 6,
  )
  let mut total = extra_bits
  for symbol in 0..<literal_frequencies.length() {
    if literal_frequencies[symbol] > 0 {
      total += literal_frequencies[symbol] * literal_bits[symbol]
    }
  }
  for symbol in 0..<command_frequencies.length() {
    if command_frequencies[symbol] > 0 {
      total += command_frequencies[symbol] * command_bits[symbol]
    }
  }
  for symbol in 0..<distance_frequencies.length() {
    if distance_frequencies[symbol] > 0 {
      total += distance_frequencies[symbol] * distance_bits[symbol]
    }
  }
  total
}

///|
/// Keeps the command-candidate whose estimated bit cost is lower, so only
/// one of two same-source parses reaches the exact writer. Ties keep
/// `first`, mirroring the strict `<` replacement rule of the exact
/// writer-order comparison this pre-selection replaces.
fn brotli_pick_estimated_command_candidate(
  data : FixedArray[Byte],
  first : BrotliCommandCandidate?,
  second : BrotliCommandCandidate?,
) -> BrotliCommandCandidate? {
  match (first, second) {
    (Some(a), Some(b)) =>
      if brotli_estimate_command_stream_bits(data, b.commands) <
        brotli_estimate_command_stream_bits(data, a.commands) {
        second
      } else {
        first
      }
    (Some(_), None) => first
    (None, _) => second
  }
}

///|
/// Plain command-array form of `brotli_pick_estimated_command_candidate`
/// for the inline (single meta-block) path.
fn brotli_pick_estimated_commands(
  data : FixedArray[Byte],
  first : Array[BrotliEncodeCommand]?,
  second : Array[BrotliEncodeCommand]?,
) -> Array[BrotliEncodeCommand]? {
  match (first, second) {
    (Some(a), Some(b)) =>
      if brotli_estimate_command_stream_bits(data, b) <
        brotli_estimate_command_stream_bits(data, a) {
        second
      } else {
        first
      }
    (Some(_), None) => first
    (None, _) => second
  }
}

///|
fn brotli_use_intermediate_four_byte_candidate(
  quality : Int32,
  data_length : Int32,
) -> Bool {
  if quality == 4 ||
    quality == 5 ||
    (quality == 6 && data_length > 65536) ||
    (quality == 7 && data_length > 65536) ||
    quality == 8 {
    true
  } else if quality >= 4 && quality <= 8 {
    false
  } else {
    (quality != 6 && quality != 7) || data_length > 65536
  }
}

///|
fn brotli_use_natural_four_byte_candidate(
  quality : Int32,
  _data_length : Int32,
) -> Bool {
  quality < 3 || quality > 8
}

///|
fn brotli_encode_uncompressed(
  data : FixedArray[Byte],
  opts : BrotliOptions,
) -> FixedArray[Byte] raise @common.FbrError {
  let writer = BrotliBitWriter::new(brotli_encoded_capacity(data.length()))
  brotli_encode_window_bits(writer, opts.window_bits)
  let mut offset = 0
  while offset < data.length() {
    let remaining = data.length() - offset
    let length = if remaining > @brotli.brotli_max_metablock_bytes {
      @brotli.brotli_max_metablock_bytes
    } else {
      remaining
    }
    brotli_write_uncompressed_metablock(writer, data, offset, length)
    offset += length
  }
  brotli_write_final_empty_metablock(writer)
  writer.finish()
}

///|
fn brotli_standard_chunk_size_for_quality(quality : Int32) -> Int32 {
  // q2..q9 need larger P3 chunks so matches and literal-context statistics
  // can cross the previous 1 MiB boundary. Keep other standard modes unchanged
  // until their target-perf tradeoff has separate evidence.
  if quality >= 2 && quality <= 9 {
    2097152
  } else {
    1048576
  }
}

///|
fn brotli_try_compressed_chunk(
  data : FixedArray[Byte],
  hash_config : BrotliHashConfig,
  is_last : Bool,
  base_offset : Int32,
  window_bits : Int32,
  quality : Int32,
  distance_cache : FixedArray[Int32],
  initial_previous_byte_1 : Int32,
  initial_previous_byte_2 : Int32,
) -> BrotliCompressedChunk? raise @common.FbrError {
  // UTF-8 literal contexts depend on the two bytes before this meta-block; for
  // non-first chunks they come from the previous chunk, not from zero padding.
  let allow_contexts = true
  if quality == 0 {
    let natural_config = brotli_natural_hash_config_for_quality(
      quality,
      window_bits~,
    )
    return brotli_try_compressed_command_candidate(
      data,
      brotli_build_simple_lz77_command_candidate(
        data, natural_config, distance_cache,
      ),
      is_last,
      None,
      quality,
      false,
      initial_previous_byte_1,
      initial_previous_byte_2,
    )
  }
  if quality <= 2 && data.length() >= 8192 {
    let natural_config = brotli_natural_hash_config_for_quality(
      quality,
      window_bits~,
    )
    return brotli_try_compressed_command_candidate(
      data,
      brotli_build_simple_lz77_command_candidate(
        data, natural_config, distance_cache,
      ),
      is_last,
      None,
      quality,
      allow_contexts,
      initial_previous_byte_1,
      initial_previous_byte_2,
    )
  }
  let shared_previous3 : FixedArray[Int32]? = if quality >= 4 &&
    quality <= 8 &&
    data.length() >= 8192 {
    Some(brotli_previous_match_positions(data, hash_config))
  } else {
    None
  }
  let best = brotli_try_compressed_command_candidate(
    data,
    match shared_previous3 {
      Some(previous) =>
        brotli_build_simple_lz77_command_candidate_with_previous(
          data, hash_config, distance_cache, previous,
        )
      None =>
        brotli_build_simple_lz77_command_candidate(
          data, hash_config, distance_cache,
        )
    },
    is_last,
    None,
    quality,
    allow_contexts,
    initial_previous_byte_1,
    initial_previous_byte_2,
  )
  let best = if brotli_use_literal_only_lz77_candidate(quality, data.length()) {
    let best = brotli_try_compressed_command_candidate(
      data,
      brotli_wrap_command_candidate(
        brotli_build_literal_only_command(data),
        distance_cache,
      ),
      is_last,
      best,
      quality,
      allow_contexts,
      initial_previous_byte_1,
      initial_previous_byte_2,
    )
    brotli_try_split_literal_only_chunk(data, is_last, best, distance_cache)
  } else {
    best
  }
  let best = brotli_try_compressed_command_candidate(
    data,
    brotli_wrap_command_candidate(
      brotli_build_identity_dictionary_commands(
        data, hash_config, base_offset, window_bits,
      ),
      distance_cache,
    ),
    is_last,
    best,
    quality,
    allow_contexts,
    initial_previous_byte_1,
    initial_previous_byte_2,
  )
  if quality >= 2 && data.length() >= 8192 {
    if quality >= 9 {
      let hq_config = brotli_high_quality_hash_config_for_quality(
        quality,
        window_bits~,
      )
      if quality >= 10 {
        let hq_config = brotli_four_byte_hash_config(hq_config)
        // q11 spends its larger speed budget on the bounded optimal-parse
        // candidate; q10 stays on the fast greedy mixed-dictionary path.
        let best = if quality >= 11 {
          brotli_try_compressed_command_candidate(
            data,
            brotli_build_bounded_shortest_path_command_candidate(
              data, hq_config, base_offset, window_bits, distance_cache,
            ),
            is_last,
            best,
            quality,
            allow_contexts,
            initial_previous_byte_1,
            initial_previous_byte_2,
          )
        } else {
          best
        }
        let mixed_candidate = brotli_build_mixed_dictionary_lz77_command_candidate(
          data, hq_config, base_offset, window_bits, distance_cache,
        )
        match mixed_candidate {
          Some(_) =>
            return brotli_try_compressed_command_candidate(
              data, mixed_candidate, is_last, best, quality, allow_contexts, initial_previous_byte_1,
              initial_previous_byte_2,
            )
          None =>
            return brotli_try_compressed_command_candidate(
              data,
              brotli_build_simple_lz77_command_candidate(
                data, hq_config, distance_cache,
              ),
              is_last,
              best,
              quality,
              allow_contexts,
              initial_previous_byte_1,
              initial_previous_byte_2,
            )
        }
      }
      // q10/q11 returned above; q9 on chunked (>64 KiB) blocks stays on the
      // 3-byte high-quality candidate to avoid the 4-byte + mixed-dictionary
      // pass overhead on large chunks.
      brotli_try_compressed_command_candidate(
        data,
        brotli_build_simple_lz77_command_candidate(
          data, hq_config, distance_cache,
        ),
        is_last,
        best,
        quality,
        allow_contexts,
        initial_previous_byte_1,
        initial_previous_byte_2,
      )
    } else {
      let natural_config = brotli_natural_hash_config_for_quality(
        quality,
        window_bits~,
      )
      let use_natural4 = brotli_use_natural_four_byte_candidate(
        quality,
        data.length(),
      )
      let use_intermediate4 = quality >= 4 &&
        brotli_use_intermediate_four_byte_candidate(quality, data.length())
      let shared_previous4 : FixedArray[Int32]? = if use_natural4 ||
        use_intermediate4 {
        Some(
          brotli_previous_match_positions(
            data,
            brotli_four_byte_hash_config(natural_config),
          ),
        )
      } else {
        None
      }
      let best = if quality < 4 {
        brotli_try_compressed_command_candidate(
          data,
          match shared_previous3 {
            Some(previous) =>
              brotli_build_simple_lz77_command_candidate_with_previous(
                data, natural_config, distance_cache, previous,
              )
            None =>
              brotli_build_simple_lz77_command_candidate(
                data, natural_config, distance_cache,
              )
          },
          is_last,
          best,
          quality,
          allow_contexts,
          initial_previous_byte_1,
          initial_previous_byte_2,
        )
      } else {
        best
      }
      let best = brotli_try_compressed_command_candidate(
        data,
        if use_natural4 {
          let natural4_config = brotli_four_byte_hash_config(natural_config)
          match shared_previous4 {
            Some(previous) =>
              brotli_build_simple_lz77_command_candidate_with_previous(
                data, natural4_config, distance_cache, previous,
              )
            None =>
              brotli_build_simple_lz77_command_candidate(
                data, natural4_config, distance_cache,
              )
          }
        } else {
          None
        },
        is_last,
        best,
        quality,
        allow_contexts,
        initial_previous_byte_1,
        initial_previous_byte_2,
      )
      if quality >= 4 && brotli_use_intermediate_lz77_candidate(quality) {
        // Build both intermediate parses first, rank them with the
        // deterministic bit-cost estimate, and give only the winner an
        // exact writer pass.
        let intermediate_config = brotli_intermediate_hash_config_for_quality(
          quality,
          window_bits~,
        )
        let intermediate3 = match shared_previous3 {
          Some(previous) =>
            brotli_build_simple_lz77_command_candidate_with_previous(
              data, intermediate_config, distance_cache, previous,
            )
          None =>
            brotli_build_simple_lz77_command_candidate(
              data, intermediate_config, distance_cache,
            )
        }
        let intermediate4 = if brotli_use_intermediate_four_byte_candidate(
            quality,
            data.length(),
          ) {
          match shared_previous4 {
            Some(previous) =>
              brotli_build_simple_lz77_command_candidate_with_previous(
                data,
                brotli_four_byte_hash_config(intermediate_config),
                distance_cache,
                previous,
              )
            None =>
              brotli_build_simple_lz77_command_candidate(
                data,
                brotli_four_byte_hash_config(intermediate_config),
                distance_cache,
              )
          }
        } else {
          None
        }
        brotli_try_compressed_command_candidate(
          data,
          brotli_pick_estimated_command_candidate(
            data, intermediate3, intermediate4,
          ),
          is_last,
          best,
          quality,
          allow_contexts,
          initial_previous_byte_1,
          initial_previous_byte_2,
        )
      } else {
        best
      }
    }
  } else {
    best
  }
}

///|
fn brotli_encode_chunked_standard(
  data : FixedArray[Byte],
  opts : BrotliOptions,
) -> FixedArray[Byte] raise @common.FbrError {
  let chunk_size = brotli_standard_chunk_size_for_quality(opts.quality)
  let writer = BrotliBitWriter::new(
    brotli_clamped_capacity(data.length(), chunk_size, 16),
  )
  brotli_encode_window_bits(writer, opts.window_bits)
  let hash_config = brotli_hash_config_for_quality(
    opts.quality,
    window_bits=opts.window_bits,
  )
  let distance_cache : FixedArray[Int32] = [4, 11, 15, 16]
  let mut offset = 0
  let mut wrote_last = false
  while offset < data.length() {
    let remaining = data.length() - offset
    let length = if remaining > chunk_size { chunk_size } else { remaining }
    let chunk = @brotli.slc(data, offset, e=offset + length)
    let is_last = offset + length == data.length()
    let previous_distance_cache = brotli_copy_distance_cache(distance_cache)
    let initial_previous_byte_1 = if offset > 0 {
      data[offset - 1].to_int()
    } else {
      0
    }
    let initial_previous_byte_2 = if offset > 1 {
      data[offset - 2].to_int()
    } else {
      0
    }
    match
      brotli_try_compressed_chunk(
        chunk,
        hash_config,
        is_last,
        offset,
        opts.window_bits,
        opts.quality,
        distance_cache,
        initial_previous_byte_1,
        initial_previous_byte_2,
      ) {
      Some(compressed) =>
        if compressed.writer.byte_len() + 1 < length + 16 {
          writer.write_from_bits(
            compressed.writer.buf,
            compressed.writer.bit_pos,
          )
          brotli_commit_distance_cache(
            distance_cache,
            compressed.distance_cache,
          )
          if is_last {
            wrote_last = true
          }
        } else {
          brotli_commit_distance_cache(distance_cache, previous_distance_cache)
          brotli_write_uncompressed_metablock(writer, data, offset, length)
        }
      None => {
        brotli_commit_distance_cache(distance_cache, previous_distance_cache)
        brotli_write_uncompressed_metablock(writer, data, offset, length)
      }
    }
    offset += length
  }
  if !wrote_last {
    brotli_write_final_empty_metablock(writer)
  }
  writer.finish()
}

///|
fn brotli_encode_standard(
  data : FixedArray[Byte],
  opts : BrotliOptions,
) -> FixedArray[Byte] raise @common.FbrError {
  if data.length() <= 262144 {
    match brotli_find_single_copy_match(data) {
      Some(match_) => {
        let compressed = brotli_encode_single_copy_match(data, opts, match_)
        if opts.quality <= 2 {
          return compressed
        }
        match
          brotli_encode_prefix_stored_single_copy_match(data, opts, match_) {
          Some(split) =>
            if split.length() < compressed.length() {
              return split
            } else {
              return compressed
            }
          None => return compressed
        }
      }
      None => ()
    }
  }
  if data.length() > 65536 {
    return brotli_encode_chunked_standard(data, opts)
  }
  if opts.quality <= 1 {
    return brotli_encode_chunked_standard(data, opts)
  }
  let hash_config = brotli_hash_config_for_quality(
    opts.quality,
    window_bits=opts.window_bits,
  )
  if data.length() <= @brotli.brotli_max_metablock_bytes {
    let mut best : BrotliBitWriter? = None
    // Large q2 inputs keep only the natural 3-byte and 4-byte candidates.
    // The primary bounded parse, the literal-only candidates, and the
    // identity-dictionary candidate never win on inputs dense enough for
    // the natural low-quality profile, and the chunked q2 path already
    // skips all of them for >64 KiB inputs.
    let q2_natural_profile = opts.quality == 2 && data.length() >= 8192
    let shared_previous3 : FixedArray[Int32]? = if opts.quality >= 4 &&
      opts.quality <= 8 &&
      data.length() >= 8192 {
      Some(brotli_previous_match_positions(data, hash_config))
    } else {
      None
    }
    if !q2_natural_profile {
      best = brotli_try_compressed_commands(
        data,
        match shared_previous3 {
          Some(previous) =>
            brotli_build_simple_lz77_commands_with_previous(
              data, hash_config, previous,
            )
          None => brotli_build_simple_lz77_commands(data, hash_config)
        },
        true,
        best,
        opts.quality,
      )
    }
    if !q2_natural_profile &&
      brotli_use_literal_only_lz77_candidate(opts.quality, data.length()) {
      best = brotli_try_compressed_commands(
        data,
        brotli_build_literal_only_command(data),
        true,
        best,
        opts.quality,
      )
      best = brotli_try_split_literal_only_metablock(data, true, best)
    }
    if !q2_natural_profile {
      best = brotli_try_compressed_commands(
        data,
        brotli_build_identity_dictionary_commands(
          data,
          hash_config,
          0,
          opts.window_bits,
        ),
        true,
        best,
        opts.quality,
      )
    }
    if data.length() >= 8192 {
      if opts.quality >= 9 {
        let hq_config = brotli_high_quality_hash_config_for_quality(
          opts.quality,
          window_bits=opts.window_bits,
        )
        if opts.quality >= 10 {
          let hq_config = brotli_four_byte_hash_config(hq_config)
          // q11 spends its larger speed budget on the bounded optimal-parse
          // candidate; q10 stays on the fast greedy mixed-dictionary path.
          if opts.quality >= 11 {
            let dp_cache : FixedArray[Int32] = [4, 11, 15, 16]
            match
              brotli_build_bounded_shortest_path_command_candidate(
                data,
                hq_config,
                0,
                opts.window_bits,
                dp_cache,
              ) {
              Some(candidate) =>
                best = brotli_try_compressed_commands(
                  data,
                  Some(candidate.commands),
                  true,
                  best,
                  opts.quality,
                )
              None => ()
            }
          }
          let mixed_commands = brotli_build_mixed_dictionary_lz77_commands(
            data,
            hq_config,
            0,
            opts.window_bits,
          )
          match mixed_commands {
            Some(cmds) =>
              best = brotli_try_compressed_commands(
                data,
                Some(cmds),
                true,
                best,
                opts.quality,
              )
            None =>
              best = brotli_try_compressed_commands(
                data,
                brotli_build_simple_lz77_commands(data, hq_config),
                true,
                best,
                opts.quality,
              )
          }
        } else {
          best = brotli_try_compressed_commands(
            data,
            brotli_build_simple_lz77_commands(data, hq_config),
            true,
            best,
            opts.quality,
          )
          let hq_config_4 = brotli_four_byte_hash_config(hq_config)
          if brotli_mixed_dictionary_may_pay(data) {
            let mixed = brotli_try_compressed_commands(
              data,
              brotli_build_mixed_dictionary_lz77_commands(
                data,
                hq_config_4,
                0,
                opts.window_bits,
              ),
              true,
              best,
              opts.quality,
            )
            match (best, mixed) {
              (Some(before), Some(after)) =>
                if after.bit_pos < before.bit_pos {
                  best = mixed
                } else {
                  best = brotli_try_compressed_commands(
                    data,
                    brotli_build_simple_lz77_commands(data, hq_config_4),
                    true,
                    mixed,
                    opts.quality,
                  )
                }
              (_, _) => best = mixed
            }
          } else {
            best = brotli_try_compressed_commands(
              data,
              brotli_build_simple_lz77_commands(data, hq_config_4),
              true,
              best,
              opts.quality,
            )
          }
        }
      } else {
        let natural_config = brotli_natural_hash_config_for_quality(
          opts.quality,
          window_bits=opts.window_bits,
        )
        let use_natural4 = brotli_use_natural_four_byte_candidate(
          opts.quality,
          data.length(),
        )
        let use_intermediate4 = opts.quality >= 4 &&
          brotli_use_intermediate_four_byte_candidate(
            opts.quality,
            data.length(),
          )
        let shared_previous4 : FixedArray[Int32]? = if use_natural4 ||
          use_intermediate4 {
          Some(
            brotli_previous_match_positions(
              data,
              brotli_four_byte_hash_config(natural_config),
            ),
          )
        } else {
          None
        }
        if opts.quality < 4 {
          best = brotli_try_compressed_commands(
            data,
            match shared_previous3 {
              Some(previous) =>
                brotli_build_simple_lz77_commands_with_previous(
                  data, natural_config, previous,
                )
              None => brotli_build_simple_lz77_commands(data, natural_config)
            },
            true,
            best,
            opts.quality,
          )
        }
        best = brotli_try_compressed_commands(
          data,
          if use_natural4 {
            let natural4_config = brotli_four_byte_hash_config(natural_config)
            match shared_previous4 {
              Some(previous) =>
                brotli_build_simple_lz77_commands_with_previous(
                  data, natural4_config, previous,
                )
              None => brotli_build_simple_lz77_commands(data, natural4_config)
            }
          } else {
            None
          },
          true,
          best,
          opts.quality,
        )
        if opts.quality >= 4 &&
          brotli_use_intermediate_lz77_candidate(opts.quality) {
          // Mirrors the chunked path: rank the two intermediate parses with
          // the deterministic bit-cost estimate and write only the winner.
          let intermediate_config = brotli_intermediate_hash_config_for_quality(
            opts.quality,
            window_bits=opts.window_bits,
          )
          let intermediate3 = match shared_previous3 {
            Some(previous) =>
              brotli_build_simple_lz77_commands_with_previous(
                data, intermediate_config, previous,
              )
            None => brotli_build_simple_lz77_commands(data, intermediate_config)
          }
          let intermediate4 = if use_intermediate4 {
            match shared_previous4 {
              Some(previous) =>
                brotli_build_simple_lz77_commands_with_previous(
                  data,
                  brotli_four_byte_hash_config(intermediate_config),
                  previous,
                )
              None =>
                brotli_build_simple_lz77_commands(
                  data,
                  brotli_four_byte_hash_config(intermediate_config),
                )
            }
          } else {
            None
          }
          best = brotli_try_compressed_commands(
            data,
            brotli_pick_estimated_commands(data, intermediate3, intermediate4),
            true,
            best,
            opts.quality,
          )
        }
      }
    }
    // The q2 natural profile skips the literal-only writers up front; when
    // the natural candidates all fail (literal-heavy input with too few
    // matches), fall back to them here so such inputs keep beating stored.
    if q2_natural_profile && best is None {
      best = brotli_try_compressed_commands(
        data,
        brotli_build_literal_only_command(data),
        true,
        best,
        opts.quality,
      )
      best = brotli_try_split_literal_only_metablock(data, true, best)
    }
    match best {
      Some(compressed) => {
        let uncompressed = brotli_encode_uncompressed(data, opts)
        let compressed_size = compressed.byte_len() + 1
        if compressed_size < uncompressed.length() {
          let writer = BrotliBitWriter::new(
            8 + compressed_size + data.length() / 8,
          )
          brotli_encode_window_bits(writer, opts.window_bits)
          writer.write_from_bits(compressed.buf, compressed.bit_pos)
          return writer.finish()
        }
      }
      None => ()
    }
  }
  brotli_encode_uncompressed(data, opts)
}

///|
fn brotli_validate_options(opts : BrotliOptions) -> Unit raise @common.FbrError {
  if opts.quality < 0 || opts.quality > 11 {
    raise @common.fbr_err(InvalidZipData, msg="Brotli quality must be 0..=11")
  }
  if opts.max_input_size < 0 {
    raise @common.fbr_err(
      InvalidZipData,
      msg="Brotli max_input_size must be >= 0",
    )
  }
  @brotli.brotli_validate_window_bits(opts.window_bits)
}

///|
let brotli_hq_max_input_size : Int32 = 256 * 1024 * 1024

///|
fn brotli_validate_input_size(
  opts : BrotliOptions,
  input_seen : Int32,
  additional : Int32,
) -> Unit raise @common.FbrError {
  if additional > opts.max_input_size - input_seen {
    raise @common.fbr_err(InvalidZipData, msg="input exceeds max_input_size")
  }
  if opts.quality >= 10 && additional > brotli_hq_max_input_size - input_seen {
    raise @common.fbr_err(
      InvalidZipData,
      msg="Brotli q10/q11 input exceeds 256 MiB safety cap",
    )
  }
}

///|
/// Compress bytes into a Brotli stream.
///
/// The current encoder backend supports Brotli quality levels 0 through 11.
pub fn brotli_sync(
  data : FixedArray[Byte],
  opts~ : BrotliOptions = BrotliOptions::default(),
) -> FixedArray[Byte] raise @common.FbrError {
  brotli_validate_options(opts)
  brotli_validate_input_size(opts, 0, data.length())
  match opts.quality {
    0..<=11 => brotli_encode_standard(data, opts)
    _ =>
      raise @common.fbr_err(InvalidZipData, msg="Brotli quality must be 0..=11")
  }
}

///|
/// Compress a `BytesView` into an immutable Brotli-compressed `Bytes` value.
pub fn brotli_bytes(
  data : BytesView,
  opts~ : BrotliOptions = BrotliOptions::default(),
) -> Bytes raise @common.FbrError {
  brotli_validate_options(opts)
  brotli_validate_input_size(opts, 0, data.length())
  Bytes::from_array(brotli_sync(data.to_fixedarray(), opts~))
}
