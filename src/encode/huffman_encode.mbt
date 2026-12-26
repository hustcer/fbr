///|
priv struct BrotliHuffmanSpec {
  symbols : FixedArray[Int32]
  count : Int32
  code_lengths : FixedArray[Byte]
  alphabet_size_max : Int32
  alphabet_size_limit : Int32
  simple : Bool
}

///|
fn brotli_write_simple_one_symbol_huffman(
  writer : BrotliBitWriter,
  symbol : Int32,
  symbol_bits : Int32,
) -> Unit {
  writer.write_bits(2, 1) // simple Huffman marker
  writer.write_bits(2, 0) // one symbol
  writer.write_bits(symbol_bits, symbol)
}

///|
fn brotli_write_simple_huffman(
  writer : BrotliBitWriter,
  symbols : FixedArray[Int32],
  count : Int32,
  symbol_bits : Int32,
) -> Unit {
  writer.write_bits(2, 1) // simple Huffman marker
  writer.write_bits(2, count - 1)
  for i in 0..<count {
    writer.write_bits(symbol_bits, symbols[i])
  }
  if count == 4 {
    writer.write_bits(1, 0)
  }
}

///|
fn brotli_contains_symbol(
  symbols : FixedArray[Int32],
  count : Int32,
  symbol : Int32,
) -> Bool {
  for i in 0..<count {
    if symbols[i] == symbol {
      return true
    }
  }
  false
}

///|
fn brotli_make_huffman_spec(
  symbols : FixedArray[Int32],
  count : Int32,
  alphabet_size_max : Int32,
  alphabet_size_limit : Int32,
) -> BrotliHuffmanSpec raise @common.FbrError {
  if count <= 0 || count > alphabet_size_limit {
    raise @common.fbr_err(BrotliInvalidHuffman, msg="invalid encoder alphabet")
  }
  let code_lengths = FixedArray::make(alphabet_size_limit, b'\x00')
  if count <= 4 {
    return {
      symbols,
      count,
      code_lengths,
      alphabet_size_max,
      alphabet_size_limit,
      simple: true,
    }
  }
  let padded_count = brotli_next_power_of_two(count)
  let bits = @brotli.brotli_log2_floor_plus_one(padded_count) - 1
  if bits > @brotli.brotli_huffman_max_code_length {
    raise @common.fbr_err(
      BrotliInvalidHuffman,
      msg="encoder alphabet too large",
    )
  }
  if padded_count > alphabet_size_limit {
    // Non-power-of-two alphabets (such as Brotli's 704-symbol command
    // alphabet with 513..=704 active symbols) cannot be padded to 2^bits.
    // Assign (bits - 1) to the first `2^bits - count` symbols and `bits` to
    // the remainder for an exact Kraft sum of 1 without dummy symbols.
    let shorter_count = padded_count - count
    let shorter_bits = (bits - 1).to_byte()
    let longer_bits = bits.to_byte()
    let out_symbols = FixedArray::make(count, 0)
    for i in 0..<count {
      let sym = symbols[i]
      out_symbols[i] = sym
      code_lengths[sym] = if i < shorter_count {
        shorter_bits
      } else {
        longer_bits
      }
    }
    return {
      symbols: out_symbols,
      count,
      code_lengths,
      alphabet_size_max,
      alphabet_size_limit,
      simple: false,
    }
  }
  for i in 0..<count {
    code_lengths[symbols[i]] = bits.to_byte()
  }
  let padded_symbols = FixedArray::make(padded_count, 0)
  for i in 0..<count {
    padded_symbols[i] = symbols[i]
  }
  let mut written = count
  let mut candidate = 0
  while written < padded_count {
    if !brotli_contains_symbol(symbols, count, candidate) {
      padded_symbols[written] = candidate
      code_lengths[candidate] = bits.to_byte()
      written += 1
    }
    candidate += 1
  }
  {
    symbols: padded_symbols,
    count: padded_count,
    code_lengths,
    alphabet_size_max,
    alphabet_size_limit,
    simple: false,
  }
}

///|
fn brotli_make_weighted_huffman_spec(
  symbols : FixedArray[Int32],
  count : Int32,
  frequencies : FixedArray[Int32],
  alphabet_size_max : Int32,
  alphabet_size_limit : Int32,
) -> BrotliHuffmanSpec raise @common.FbrError {
  if count <= 4 {
    return brotli_make_huffman_spec(
      symbols, count, alphabet_size_max, alphabet_size_limit,
    )
  }
  if count > 16 {
    let (tree_lengths, _) = h_tree(
      frequencies, @brotli.brotli_huffman_max_code_length,
    )
    if tree_lengths.length() == 0 {
      return brotli_make_huffman_spec(
        symbols, count, alphabet_size_max, alphabet_size_limit,
      )
    }
    let code_lengths = FixedArray::make(alphabet_size_limit, b'\x00')
    for i in 0..<tree_lengths.length() {
      code_lengths[i] = tree_lengths[i]
    }
    return {
      symbols,
      count,
      code_lengths,
      alphabet_size_max,
      alphabet_size_limit,
      simple: false,
    }
  }
  let node_count = count * 2 - 1
  let weights = FixedArray::make(node_count, 0)
  let parents = FixedArray::make(node_count, -1)
  let min_symbols = FixedArray::make(node_count, 0)
  for i in 0..<count {
    let symbol = symbols[i]
    let frequency = frequencies[symbol]
    weights[i] = if frequency <= 0 { 1 } else { frequency }
    min_symbols[i] = symbol
  }
  for node in count..<node_count {
    let mut first = -1
    let mut second = -1
    for candidate in 0..<node {
      if parents[candidate] == -1 {
        if first == -1 ||
          weights[candidate] < weights[first] ||
          (
            weights[candidate] == weights[first] &&
            min_symbols[candidate] < min_symbols[first]
          ) {
          second = first
          first = candidate
        } else if second == -1 ||
          weights[candidate] < weights[second] ||
          (
            weights[candidate] == weights[second] &&
            min_symbols[candidate] < min_symbols[second]
          ) {
          second = candidate
        }
      }
    }
    if first < 0 || second < 0 {
      raise @common.fbr_err(BrotliInvalidHuffman, msg="invalid weighted tree")
    }
    parents[first] = node
    parents[second] = node
    weights[node] = weights[first] + weights[second]
    min_symbols[node] = if min_symbols[first] < min_symbols[second] {
      min_symbols[first]
    } else {
      min_symbols[second]
    }
  }
  let code_lengths = FixedArray::make(alphabet_size_limit, b'\x00')
  for i in 0..<count {
    let mut depth = 0
    let mut node = i
    while parents[node] >= 0 {
      depth += 1
      node = parents[node]
    }
    if depth <= 0 || depth > @brotli.brotli_huffman_max_code_length {
      return brotli_make_huffman_spec(
        symbols, count, alphabet_size_max, alphabet_size_limit,
      )
    }
    code_lengths[symbols[i]] = depth.to_byte()
  }
  {
    symbols,
    count,
    code_lengths,
    alphabet_size_max,
    alphabet_size_limit,
    simple: false,
  }
}

///|
fn brotli_find_fixed_prefix_payload(
  value : Int32,
) -> (Int32, Int32) raise @common.FbrError {
  for i in 0..<@brotli.brotli_code_length_prefix_value.length() {
    if @brotli.brotli_code_length_prefix_value[i] == value {
      let bits = @brotli.brotli_code_length_prefix_length[i]
      return (bits, i & ((1 << bits) - 1))
    }
  }
  raise @common.fbr_err(
    BrotliInvalidHuffman,
    msg="missing fixed prefix payload",
  )
}

///|
fn brotli_huffman_payload_from_lengths(
  code_lengths : FixedArray[Byte],
  alphabet_size : Int32,
  target : Int32,
) -> BrotliCommandPrefix raise @common.FbrError {
  if target < 0 || target >= alphabet_size {
    raise @common.fbr_err(BrotliInvalidHuffman, msg="target outside alphabet")
  }
  let count = FixedArray::make(@brotli.brotli_huffman_max_code_length + 1, 0)
  for symbol in 0..<alphabet_size {
    let len = code_lengths[symbol].to_int()
    if len > 0 {
      count[len] += 1
    }
  }
  let next_code = FixedArray::make(
    @brotli.brotli_huffman_max_code_length + 1,
    0,
  )
  let mut code = 0
  for bits in 1..<=@brotli.brotli_huffman_max_code_length {
    code = (code + count[bits - 1]) << 1
    next_code[bits] = code
  }
  for symbol in 0..<alphabet_size {
    let len = code_lengths[symbol].to_int()
    if len != 0 {
      let reversed = @brotli.brotli_reverse_bits(next_code[len], len)
      next_code[len] += 1
      if symbol == target {
        return {
          symbol: target,
          insert_extra: reversed,
          copy_extra: 0,
          insert_extra_bits: len,
          copy_extra_bits: 0,
        }
      }
    }
  }
  raise @common.fbr_err(BrotliInvalidHuffman, msg="target has no Huffman code")
}

///|
fn brotli_complex_huffman_last_nonzero(spec : BrotliHuffmanSpec) -> Int32 {
  let mut last_nonzero = 0
  for i in 0..<spec.alphabet_size_limit {
    if spec.code_lengths[i] != b'\x00' {
      last_nonzero = i
    }
  }
  last_nonzero
}

///|
fn brotli_add_complex_code_length_symbols(
  spec : BrotliHuffmanSpec,
  code_length_symbols : FixedArray[Int32],
  count : Int32,
  last_nonzero : Int32,
) -> Int32 {
  let mut count = count
  let mut symbol = 0
  while symbol <= last_nonzero {
    let length = spec.code_lengths[symbol].to_int()
    if length == 0 {
      let mut run = 1
      while symbol + run <= last_nonzero &&
            spec.code_lengths[symbol + run] == b'\x00' {
        run += 1
      }
      if run >= 3 {
        count = brotli_add_unique_symbol(
          code_length_symbols, count, @brotli.brotli_repeat_zero_code_length,
        )
        let remainder = if run > 10 { 1 } else { run % 10 }
        if remainder == 1 || remainder == 2 {
          count = brotli_add_unique_symbol(code_length_symbols, count, 0)
        }
      } else {
        count = brotli_add_unique_symbol(code_length_symbols, count, 0)
      }
      symbol += run
    } else {
      let mut run = 1
      while symbol + run <= last_nonzero &&
            spec.code_lengths[symbol + run].to_int() == length {
        run += 1
      }
      count = brotli_add_unique_symbol(code_length_symbols, count, length)
      if run >= 4 {
        count = brotli_add_unique_symbol(
          code_length_symbols, count, @brotli.brotli_repeat_previous_code_length,
        )
      }
      symbol += run
    }
  }
  count
}

///|
fn brotli_write_complex_code_lengths(
  writer : BrotliBitWriter,
  spec : BrotliHuffmanSpec,
  code_length_code_lengths : FixedArray[Byte],
  last_nonzero : Int32,
) -> Unit raise @common.FbrError {
  let mut symbol = 0
  while symbol <= last_nonzero {
    let length = spec.code_lengths[symbol].to_int()
    if length == 0 {
      let mut run = 1
      while symbol + run <= last_nonzero &&
            spec.code_lengths[symbol + run] == b'\x00' {
        run += 1
      }
      let run_length = run
      while run > 10 {
        let payload = brotli_huffman_payload_from_lengths(
          code_length_code_lengths, @brotli.brotli_num_code_length_codes, @brotli.brotli_repeat_zero_code_length,
        )
        writer.write_bits(payload.insert_extra_bits, payload.insert_extra)
        writer.write_bits(3, 7)
        run -= 10
        let zero_payload = brotli_huffman_payload_from_lengths(
          code_length_code_lengths, @brotli.brotli_num_code_length_codes, 0,
        )
        writer.write_bits(
          zero_payload.insert_extra_bits,
          zero_payload.insert_extra,
        )
        run -= 1
      }
      if run >= 3 {
        let payload = brotli_huffman_payload_from_lengths(
          code_length_code_lengths, @brotli.brotli_num_code_length_codes, @brotli.brotli_repeat_zero_code_length,
        )
        writer.write_bits(payload.insert_extra_bits, payload.insert_extra)
        writer.write_bits(3, run - 3)
        run = 0
      }
      while run > 0 {
        let payload = brotli_huffman_payload_from_lengths(
          code_length_code_lengths, @brotli.brotli_num_code_length_codes, 0,
        )
        writer.write_bits(payload.insert_extra_bits, payload.insert_extra)
        run -= 1
      }
      symbol += run_length
    } else {
      let mut run = 1
      while symbol + run <= last_nonzero &&
            spec.code_lengths[symbol + run].to_int() == length {
        run += 1
      }
      let run_length = run
      let payload = brotli_huffman_payload_from_lengths(
        code_length_code_lengths, @brotli.brotli_num_code_length_codes, length,
      )
      writer.write_bits(payload.insert_extra_bits, payload.insert_extra)
      run -= 1
      while run > 6 {
        let repeat_payload = brotli_huffman_payload_from_lengths(
          code_length_code_lengths, @brotli.brotli_num_code_length_codes, @brotli.brotli_repeat_previous_code_length,
        )
        writer.write_bits(
          repeat_payload.insert_extra_bits,
          repeat_payload.insert_extra,
        )
        writer.write_bits(2, 3)
        run -= 6
        writer.write_bits(payload.insert_extra_bits, payload.insert_extra)
        run -= 1
      }
      if run >= 3 {
        let repeat_payload = brotli_huffman_payload_from_lengths(
          code_length_code_lengths, @brotli.brotli_num_code_length_codes, @brotli.brotli_repeat_previous_code_length,
        )
        writer.write_bits(
          repeat_payload.insert_extra_bits,
          repeat_payload.insert_extra,
        )
        writer.write_bits(2, run - 3)
        run = 0
      }
      while run > 0 {
        writer.write_bits(payload.insert_extra_bits, payload.insert_extra)
        run -= 1
      }
      symbol += run_length
    }
  }
}

///|
fn brotli_write_complex_huffman(
  writer : BrotliBitWriter,
  spec : BrotliHuffmanSpec,
) -> Unit raise @common.FbrError {
  writer.write_bits(2, 0) // complex Huffman marker, skip 0
  let last_nonzero = brotli_complex_huffman_last_nonzero(spec)
  let code_length_symbols = FixedArray::make(
    @brotli.brotli_num_code_length_codes, 0,
  )
  let mut code_length_count = brotli_add_unique_symbol(
    code_length_symbols, 0, 0,
  )
  code_length_count = brotli_add_complex_code_length_symbols(
    spec, code_length_symbols, code_length_count, last_nonzero,
  )
  let code_length_code_lengths = FixedArray::make(
    @brotli.brotli_num_code_length_codes, b'\x00',
  )
  let padded_count = brotli_next_power_of_two(code_length_count)
  if padded_count <= @brotli.brotli_num_code_length_codes {
    let bits = @brotli.brotli_log2_floor_plus_one(padded_count) - 1
    for i in 0..<code_length_count {
      code_length_code_lengths[code_length_symbols[i]] = bits.to_byte()
    }
    let mut written = code_length_count
    let mut candidate = 0
    while written < padded_count {
      if !brotli_contains_symbol(
          code_length_symbols, code_length_count, candidate,
        ) {
        code_length_symbols[written] = candidate
        code_length_code_lengths[candidate] = bits.to_byte()
        written += 1
      }
      candidate += 1
    }
  } else {
    let frequencies = FixedArray::make(@brotli.brotli_num_code_length_codes, 0)
    for i in 0..<code_length_count {
      frequencies[code_length_symbols[i]] += 1
    }
    let (tree_lengths, _) = h_tree(frequencies, 5)
    if tree_lengths.length() == 0 {
      raise @common.fbr_err(
        BrotliInvalidHuffman,
        msg="code-length alphabet too large",
      )
    }
    for i in 0..<tree_lengths.length() {
      code_length_code_lengths[i] = tree_lengths[i]
    }
  }
  let mut space = 32
  for i in 0..<@brotli.brotli_code_length_code_order.length() {
    let symbol = @brotli.brotli_code_length_code_order[i]
    let value = code_length_code_lengths[symbol].to_int()
    let (payload_bits, payload) = brotli_find_fixed_prefix_payload(value)
    writer.write_bits(payload_bits, payload)
    if value != 0 {
      space -= 32 >> value
      if space == 0 {
        break
      }
    }
  }
  brotli_write_complex_code_lengths(
    writer, spec, code_length_code_lengths, last_nonzero,
  )
}

///|
fn brotli_write_huffman_spec(
  writer : BrotliBitWriter,
  spec : BrotliHuffmanSpec,
) -> Unit raise @common.FbrError {
  if spec.simple {
    let symbol_bits = @brotli.brotli_log2_floor_plus_one(
      spec.alphabet_size_max - 1,
    )
    brotli_write_simple_huffman(writer, spec.symbols, spec.count, symbol_bits)
  } else {
    brotli_write_complex_huffman(writer, spec)
  }
}

///|
fn brotli_simple_huffman_payload(
  symbols : FixedArray[Int32],
  count : Int32,
  target : Int32,
) -> BrotliCommandPrefix raise @common.FbrError {
  let table = @brotli.brotli_build_simple_huffman_table(
    symbols,
    count - 1,
    @brotli.brotli_huffman_table_bits,
  )
  for index in 0..<(1 << @brotli.brotli_huffman_table_bits) {
    let entry = table[index]
    let entry_bits = @brotli.brotli_huffman_code_bits(entry)
    if @brotli.brotli_huffman_code_value(entry) == target {
      let mask = if entry_bits == 0 { 0 } else { (1 << entry_bits) - 1 }
      return {
        symbol: target,
        insert_extra: index & mask,
        copy_extra: 0,
        insert_extra_bits: entry_bits,
        copy_extra_bits: 0,
      }
    }
  }
  raise @common.fbr_err(
    BrotliInvalidHuffman,
    msg="symbol missing from simple tree",
  )
}

///|
fn brotli_huffman_spec_payload(
  spec : BrotliHuffmanSpec,
  target : Int32,
) -> BrotliCommandPrefix raise @common.FbrError {
  if spec.simple {
    brotli_simple_huffman_payload(spec.symbols, spec.count, target)
  } else {
    brotli_huffman_payload_from_lengths(
      spec.code_lengths,
      spec.alphabet_size_limit,
      target,
    )
  }
}

///|
fn brotli_huffman_payload_table(
  spec : BrotliHuffmanSpec,
) -> FixedArray[BrotliCommandPrefix] raise @common.FbrError {
  let empty_payload = {
    symbol: -1,
    insert_extra: 0,
    copy_extra: 0,
    insert_extra_bits: 0,
    copy_extra_bits: 0,
  }
  let payloads = FixedArray::make(spec.alphabet_size_limit, empty_payload)
  if spec.simple {
    for i in 0..<spec.count {
      let symbol = spec.symbols[i]
      payloads[symbol] = brotli_simple_huffman_payload(
        spec.symbols,
        spec.count,
        symbol,
      )
    }
    return payloads
  }
  let count = FixedArray::make(@brotli.brotli_huffman_max_code_length + 1, 0)
  for symbol in 0..<spec.alphabet_size_limit {
    let len = spec.code_lengths[symbol].to_int()
    if len > 0 {
      count[len] += 1
    }
  }
  let next_code = FixedArray::make(
    @brotli.brotli_huffman_max_code_length + 1,
    0,
  )
  let mut code = 0
  for bits in 1..<=@brotli.brotli_huffman_max_code_length {
    code = (code + count[bits - 1]) << 1
    next_code[bits] = code
  }
  for symbol in 0..<spec.alphabet_size_limit {
    let len = spec.code_lengths[symbol].to_int()
    if len != 0 {
      let reversed = @brotli.brotli_reverse_bits(next_code[len], len)
      next_code[len] += 1
      payloads[symbol] = {
        symbol,
        insert_extra: reversed,
        copy_extra: 0,
        insert_extra_bits: len,
        copy_extra_bits: 0,
      }
    }
  }
  payloads
}

///|
/// Increment `frequencies[symbol]` and append `symbol` to `symbols` in O(1)
/// the first time it is observed, preserving first-seen insertion order.
fn brotli_record_symbol(
  symbols : FixedArray[Int32],
  frequencies : FixedArray[Int32],
  count : Int32,
  symbol : Int32,
) -> Int32 {
  let prev = frequencies[symbol]
  frequencies[symbol] = prev + 1
  if prev == 0 {
    symbols[count] = symbol
    count + 1
  } else {
    count
  }
}

///|
fn brotli_add_unique_symbol(
  symbols : FixedArray[Int32],
  count : Int32,
  symbol : Int32,
) -> Int32 {
  for i in 0..<count {
    if symbols[i] == symbol {
      return count
    }
  }
  if count >= symbols.length() {
    return count + 1
  }
  symbols[count] = symbol
  count + 1
}
