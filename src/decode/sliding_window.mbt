///|
/// Bounded sliding-window ring buffer for incremental Brotli streaming decode.
///
/// The backing buffer starts small (`min(4096, 1 << window_bits)`) and grows
/// geometrically on demand up to at most `1 << window_bits`. Once it reaches
/// `window_size`, writes wrap modulo `window_size` so peak window memory stays
/// O(1 << window_bits) regardless of total stream output length.
priv struct BrotliSlidingWindow {
  mut buf : FixedArray[Byte]
  window_size : Int32
  window_mask : Int32
  mut write_pos : Int32
  mut pending_len : Int32
  mut total_output : Int32
  max_output_size : Int32
  dict_scratch : FixedArray[Byte]
}

///|
fn BrotliSlidingWindow::new(
  window_bits : Int32,
  max_output_size : Int32,
) -> BrotliSlidingWindow {
  let window_size = 1 << window_bits
  let mut initial_cap = if window_size < 4096 { window_size } else { 4096 }
  if max_output_size >= 0 && max_output_size < initial_cap {
    initial_cap = max_output_size
  }
  {
    buf: FixedArray::make(initial_cap, b'\x00'),
    window_size,
    window_mask: window_size - 1,
    write_pos: 0,
    pending_len: 0,
    total_output: 0,
    max_output_size,
    dict_scratch: FixedArray::make(64, b'\x00'),
  }
}

///|
fn BrotliSlidingWindow::available_pending_space(
  self : BrotliSlidingWindow,
) -> Int32 {
  self.window_size - self.pending_len
}

///|
fn BrotliSlidingWindow::check_output_limit(
  self : BrotliSlidingWindow,
  additional : Int32,
) -> Unit raise @common.FbrError {
  if additional < 0 {
    raise @common.fbr_err(
      BrotliInvalidMetablock,
      msg="negative Brotli output length",
    )
  }
  if self.max_output_size < 0 ||
    additional > self.max_output_size - self.total_output {
    raise @common.fbr_err(InvalidZipData, msg="output exceeds max_output_size")
  }
}

///|
fn BrotliSlidingWindow::ensure_ring_capacity(
  self : BrotliSlidingWindow,
  additional : Int32,
) -> Unit {
  if self.buf.length() >= self.window_size {
    return
  }
  let needed = self.write_pos + additional
  if needed <= self.buf.length() {
    return
  }
  let target = if needed > self.window_size { self.window_size } else { needed }
  let mut cap = self.buf.length()
  if cap < 64 {
    cap = 64
  }
  while cap < target {
    if cap >= self.window_size / 2 {
      cap = self.window_size
      break
    }
    cap *= 2
  }
  if cap > self.window_size {
    cap = self.window_size
  }
  let grown = FixedArray::make(cap, b'\x00')
  if self.write_pos > 0 {
    self.buf.blit_to(grown, len=self.write_pos, src_offset=0, dst_offset=0)
  }
  self.buf = grown
}

///|
fn BrotliSlidingWindow::prev_byte_1(self : BrotliSlidingWindow) -> Int32 {
  if self.total_output >= 1 {
    self.buf[(self.write_pos - 1) & self.window_mask].to_int()
  } else {
    0
  }
}

///|
fn BrotliSlidingWindow::prev_byte_2(self : BrotliSlidingWindow) -> Int32 {
  if self.total_output >= 2 {
    self.buf[(self.write_pos - 2) & self.window_mask].to_int()
  } else {
    0
  }
}

///|
fn BrotliSlidingWindow::write_byte(
  self : BrotliSlidingWindow,
  value : Byte,
) -> Unit raise @common.FbrError {
  self.check_output_limit(1)
  if self.buf.length() < self.window_size && self.write_pos >= self.buf.length() {
    self.ensure_ring_capacity(1)
  }
  self.buf[self.write_pos] = value
  self.write_pos = (self.write_pos + 1) & self.window_mask
  self.total_output += 1
  self.pending_len += 1
}

///|
/// Append `len` bytes from `src[src_offset..]` into the sliding window.
/// Caller guarantees `len <= self.available_pending_space()` and output limit
/// was checked.
fn BrotliSlidingWindow::write_slice_unchecked(
  self : BrotliSlidingWindow,
  src : FixedArray[Byte],
  src_offset : Int32,
  len : Int32,
) -> Unit {
  if len <= 0 {
    return
  }
  self.ensure_ring_capacity(len)
  let first = {
    let tail = self.buf.length() - self.write_pos
    if len < tail {
      len
    } else {
      tail
    }
  }
  src.blit_to(self.buf, len=first, src_offset~, dst_offset=self.write_pos)
  let rem = len - first
  if rem > 0 {
    src.blit_to(self.buf, len=rem, src_offset=src_offset + first, dst_offset=0)
  }
  self.write_pos = (self.write_pos + len) & self.window_mask
  self.total_output += len
  self.pending_len += len
}

///|
/// Read `len` uncompressed bytes from `reader` into the sliding window.
/// Caller guarantees `len <= self.available_pending_space()` and
/// `len <= reader.available_bytes()`.
fn BrotliSlidingWindow::write_from_reader(
  self : BrotliSlidingWindow,
  reader : BrotliBitReader,
  len : Int32,
) -> Unit raise @common.FbrError {
  if len <= 0 {
    return
  }
  self.check_output_limit(len)
  self.ensure_ring_capacity(len)
  let first = {
    let tail = self.buf.length() - self.write_pos
    if len < tail {
      len
    } else {
      tail
    }
  }
  reader.take_bytes(self.buf, self.write_pos, first)
  let rem = len - first
  if rem > 0 {
    reader.take_bytes(self.buf, 0, rem)
  }
  self.write_pos = (self.write_pos + len) & self.window_mask
  self.total_output += len
  self.pending_len += len
}

///|
/// Copy `length` bytes from `distance` bytes behind `write_pos` in the sliding
/// window, handling both wrap-around and overlapping copies (`distance < length`).
/// Caller guarantees `0 < distance <= min(total_output, max_backward_distance)`,
/// `length <= self.available_pending_space()`, and output limit was checked.
fn BrotliSlidingWindow::copy_from_distance_chunk(
  self : BrotliSlidingWindow,
  distance : Int32,
  length : Int32,
) -> Unit raise @common.FbrError {
  if length <= 0 {
    return
  }
  if distance <= 0 || distance > self.total_output {
    raise @common.fbr_err(
      BrotliInvalidDistance,
      msg="Brotli backward distance out of range",
    )
  }
  self.ensure_ring_capacity(length)
  let buf = self.buf
  let mask = self.window_mask
  let src = (self.write_pos - distance) & mask
  let dst = self.write_pos
  if distance >= length &&
    src + length <= buf.length() &&
    dst + length <= buf.length() {
    buf.blit_to(buf, len=length, src_offset=src, dst_offset=dst)
  } else if distance == 1 {
    let value = buf[src]
    let mut d = dst
    for _ in 0..<length {
      buf[d] = value
      d = (d + 1) & mask
    }
  } else {
    let mut s = src
    let mut d = dst
    for _ in 0..<length {
      buf[d] = buf[s]
      s = (s + 1) & mask
      d = (d + 1) & mask
    }
  }
  self.write_pos = (self.write_pos + length) & mask
  self.total_output += length
  self.pending_len += length
}

///|
/// Decode a transformed RFC 7932 static dictionary word into the sliding window
/// and return the number of bytes produced.
/// Caller guarantees `self.available_pending_space() >= 64`.
fn BrotliSlidingWindow::copy_from_dictionary_after_max_distance(
  self : BrotliSlidingWindow,
  distance : Int32,
  length : Int32,
  max_distance : Int32,
  max_output_len : Int32,
) -> Int32 raise @common.FbrError {
  let (word_offset, transform_index) = brotli_resolve_dictionary_word(
    distance,
    length,
    max_distance,
    self.total_output,
  )
  let resolved = brotli_resolve_dictionary_transform(
    word_offset,
    length,
    transform_index,
    max_output_len~,
  )
  self.check_output_limit(resolved.total_length)
  let scratch = if resolved.total_length <= self.dict_scratch.length() {
    self.dict_scratch
  } else {
    FixedArray::make(resolved.total_length, b'\x00')
  }
  brotli_blit_transformed_dictionary_word(scratch, 0, resolved)
  self.write_slice_unchecked(scratch, 0, resolved.total_length)
  resolved.total_length
}

///|
/// Drain all pending (un-emitted) bytes from the sliding window.
/// When `emit` is `false` (no `ondata` callback registered), drops the pending
/// count without allocating a chunk buffer.
fn BrotliSlidingWindow::take_pending(
  self : BrotliSlidingWindow,
  emit : Bool,
) -> FixedArray[Byte]? {
  let length = self.pending_len
  if length <= 0 {
    return None
  }
  self.pending_len = 0
  if !emit {
    return None
  }
  let out = FixedArray::make(length, b'\x00')
  let start = (self.write_pos - length) & self.window_mask
  let first = {
    let tail = self.buf.length() - start
    if length < tail {
      length
    } else {
      tail
    }
  }
  self.buf.blit_to(out, len=first, src_offset=start, dst_offset=0)
  let rem = length - first
  if rem > 0 {
    self.buf.blit_to(out, len=rem, src_offset=0, dst_offset=first)
  }
  Some(out)
}
