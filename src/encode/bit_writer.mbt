///|
priv struct BrotliBitWriter {
  mut buf : FixedArray[Byte]
  mut bit_pos : Int64
}

///|
fn BrotliBitWriter::new(capacity : Int32) -> BrotliBitWriter {
  let cap = if capacity < 0 { 0 } else { capacity }
  { buf: FixedArray::make(cap, b'\x00'), bit_pos: 0L, }
}

///|
fn BrotliBitWriter::byte_len(self : BrotliBitWriter) -> Int32 {
  ((self.bit_pos + 7L) >> 3).to_int()
}

///|
fn BrotliBitWriter::ensure_bytes(
  self : BrotliBitWriter,
  required : Int32,
) -> Unit {
  if required <= self.buf.length() {
    return
  }
  let max_cap = @brotli.max_int_val()
  let mut cap = self.buf.length()
  if cap < 64 {
    cap = 64
  }
  while cap < required {
    if cap > max_cap / 2 {
      cap = required
      break
    }
    cap *= 2
  }
  let grown = FixedArray::make(cap, b'\x00')
  let used = self.byte_len()
  if used > 0 {
    self.buf.blit_to(grown, len=used, src_offset=0, dst_offset=0)
  }
  self.buf = grown
}

///|
fn BrotliBitWriter::write_bits(
  self : BrotliBitWriter,
  count : Int32,
  value : Int32,
) -> Unit {
  if count <= 0 {
    return
  }
  let bit_pos = self.bit_pos
  let end_byte = ((bit_pos + count.to_int64() + 7L) >> 3).to_int()
  if end_byte > self.buf.length() {
    self.ensure_bytes(end_byte)
  }
  let bit_index = (bit_pos & 7L).to_int()
  let space_in_byte = 8 - bit_index
  // Fast path: fits in the current byte.
  if count <= space_in_byte {
    let byte_index = (bit_pos >> 3).to_int()
    self.buf[byte_index] = (self.buf[byte_index].to_int() |
    ((value & ((1 << count) - 1)) << bit_index)).to_byte()
    self.bit_pos = bit_pos + count.to_int64()
    return
  }
  // Slow path: bits span multiple bytes.
  let mut remaining = count
  let mut value = value
  while remaining > 0 {
    let byte_index = (self.bit_pos >> 3).to_int()
    let bit_index = (self.bit_pos & 7L).to_int()
    let space = 8 - bit_index
    let take = if remaining < space { remaining } else { space }
    let mask = (1 << take) - 1
    let part = value & mask
    self.buf[byte_index] = (self.buf[byte_index].to_int() | (part << bit_index)).to_byte()
    self.bit_pos += take.to_int64()
    value = value >> take
    remaining -= take
  }
}

///|
fn BrotliBitWriter::align_to_byte(self : BrotliBitWriter) -> Unit {
  let extra = self.bit_pos & 7L
  if extra != 0L {
    self.bit_pos += 8L - extra
  }
}

///|
fn BrotliBitWriter::write_bytes(
  self : BrotliBitWriter,
  data : FixedArray[Byte],
  offset : Int32,
  length : Int32,
) -> Unit {
  self.align_to_byte()
  if length <= 0 {
    return
  }
  let byte_offset = (self.bit_pos >> 3).to_int()
  let end_byte64 = (self.bit_pos >> 3) + length.to_int64()
  if end_byte64 > self.buf.length().to_int64() {
    self.ensure_bytes(end_byte64.to_int())
  }
  data.blit_to(self.buf, len=length, src_offset=offset, dst_offset=byte_offset)
  self.bit_pos += length.to_int64() << 3
}

///|
fn BrotliBitWriter::write_from_bits(
  self : BrotliBitWriter,
  data : FixedArray[Byte],
  bit_count : Int64,
) -> Unit {
  if bit_count <= 0L {
    return
  }
  let end_byte = ((self.bit_pos + bit_count + 7L) >> 3).to_int()
  if end_byte > self.buf.length() {
    self.ensure_bytes(end_byte)
  }
  let mut pos = 0L
  // Fast path: when the destination is byte-aligned, blit whole bytes
  // directly into the output buffer; only the trailing < 8 bits fall
  // back to per-bit writes.
  if (self.bit_pos & 7L) == 0L && bit_count >= 8L {
    let full_bytes = (bit_count >> 3).to_int()
    let byte_offset = (self.bit_pos >> 3).to_int()
    data.blit_to(self.buf, len=full_bytes, src_offset=0, dst_offset=byte_offset)
    let copied_bits = full_bytes.to_int64() << 3
    self.bit_pos += copied_bits
    pos = copied_bits
  }
  // Push remaining whole bytes at unaligned destinations through the
  // bit-spanning write_bits slow path eight bits at a time to skip the
  // per-bit dispatch.
  while pos + 8L <= bit_count {
    let bit_offset = (pos & 7L).to_int()
    let byte_index = (pos >> 3).to_int()
    let low = data[byte_index].to_int() >> bit_offset
    let high = if bit_offset != 0 {
      data[byte_index + 1].to_int() << (8 - bit_offset)
    } else {
      0
    }
    self.write_bits(8, (low | high) & 0xff)
    pos += 8L
  }
  while pos < bit_count {
    let bit = (data[(pos >> 3).to_int()].to_int() >> (pos & 7L).to_int()) & 1
    self.write_bits(1, bit)
    pos += 1L
  }
}

///|
fn BrotliBitWriter::finish(self : BrotliBitWriter) -> FixedArray[Byte] {
  @brotli.trim_buf(self.buf, self.byte_len())
}

///|
fn brotli_encode_window_bits(
  writer : BrotliBitWriter,
  window_bits : Int32,
) -> Unit raise @common.FbrError {
  @brotli.brotli_validate_window_bits(window_bits)
  if window_bits == 16 {
    writer.write_bits(1, 0)
  } else if window_bits == 17 {
    writer.write_bits(1, 1)
    writer.write_bits(3, 0)
    writer.write_bits(3, 0)
  } else if window_bits >= 18 && window_bits <= 24 {
    writer.write_bits(1, 1)
    writer.write_bits(3, window_bits - 17)
  } else if window_bits == 10 {
    writer.write_bits(1, 1)
    writer.write_bits(3, 0)
    writer.write_bits(3, 2)
  } else {
    writer.write_bits(1, 1)
    writer.write_bits(3, 0)
    writer.write_bits(3, window_bits - 8)
  }
}

///|
fn brotli_metablock_mnibbles(length : Int32) -> Int32 {
  if length <= 1 << 16 {
    0
  } else if length <= 1 << 20 {
    1
  } else {
    2
  }
}

///|
fn brotli_write_length_nibbles(
  writer : BrotliBitWriter,
  length : Int32,
  mnibbles : Int32,
) -> Unit {
  let encoded = length - 1
  for i in 0..<(mnibbles + 4) {
    writer.write_bits(4, (encoded >> (i * 4)) & 0xf)
  }
}

///|
fn brotli_write_metablock_header(
  writer : BrotliBitWriter,
  length : Int32,
  is_last : Bool,
  is_uncompressed : Bool,
) -> Unit {
  let mnibbles = brotli_metablock_mnibbles(length)
  writer.write_bits(1, if is_last { 1 } else { 0 })
  if is_last {
    writer.write_bits(1, 0) // not empty
  }
  writer.write_bits(2, mnibbles)
  brotli_write_length_nibbles(writer, length, mnibbles)
  if !is_last {
    writer.write_bits(1, if is_uncompressed { 1 } else { 0 })
  }
}

///|
fn brotli_write_uncompressed_metablock(
  writer : BrotliBitWriter,
  data : FixedArray[Byte],
  offset : Int32,
  length : Int32,
) -> Unit {
  brotli_write_metablock_header(writer, length, false, true)
  writer.write_bytes(data, offset, length)
}

///|
fn brotli_write_final_empty_metablock(writer : BrotliBitWriter) -> Unit {
  writer.write_bits(1, 1) // ISLAST
  writer.write_bits(1, 1) // ISLASTEMPTY
}

///|
fn brotli_clamped_capacity(
  input_len : Int32,
  block_size : Int32,
  per_block_overhead : Int32,
) -> Int32 {
  let input_len64 = input_len.to_int64()
  let block_size64 = block_size.to_int64()
  let blocks = if input_len64 <= 0L {
    0L
  } else {
    (input_len64 + block_size64 - 1L) / block_size64
  }
  let cap64 = input_len64 + 8L + blocks * per_block_overhead.to_int64()
  let max_cap64 = @brotli.max_int_val().to_int64()
  if cap64 > max_cap64 {
    @brotli.max_int_val()
  } else {
    cap64.to_int()
  }
}

///|
fn brotli_encoded_capacity(input_len : Int32) -> Int32 {
  brotli_clamped_capacity(input_len, @brotli.brotli_max_metablock_bytes, 8)
}

///|
fn brotli_write_var_len_uint8(writer : BrotliBitWriter, value : Int32) -> Unit {
  if value == 0 {
    writer.write_bits(1, 0)
  } else if value == 1 {
    writer.write_bits(1, 1)
    writer.write_bits(3, 0)
  } else {
    let mut bits = 1
    while bits < 8 && value >= 1 << (bits + 1) {
      bits += 1
    }
    writer.write_bits(1, 1)
    writer.write_bits(3, bits)
    writer.write_bits(bits, value - (1 << bits))
  }
}

///|
fn brotli_next_power_of_two(value : Int32) -> Int32 {
  let mut power = 1
  while power < value {
    power *= 2
  }
  power
}
