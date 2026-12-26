///|
/// Incremental Brotli decompressor.
///
/// Input chunks are decoded as soon as complete Brotli meta-blocks are
/// available. Produced chunks are emitted through `ondata`.
pub(all) struct UnbrotliStream {
  /// Called with decompressed data as complete meta-blocks are decoded.
  mut ondata : @common.FbrStreamHandler?
  priv opts : UnbrotliOptions
  priv mut input : FixedArray[Byte]
  priv mut input_len : Int32
  priv mut input_seen : Int32
  priv mut reader : BrotliBitReader?
  priv mut output : BrotliOutputBuilder
  priv mut state : BrotliDecoderState?
  priv mut emitted_len : Int32
  priv mut header_read : Bool
  priv mut finished : Bool
  priv mut failed : Bool
  priv mut in_callback : Bool
}

///|
/// Create a Brotli decompression stream.
pub fn UnbrotliStream::new(
  opts~ : UnbrotliOptions = UnbrotliOptions::default(),
) -> UnbrotliStream {
  let stream_opts = {
    out: None,
    max_output_size: opts.max_output_size,
    max_input_size: opts.max_input_size,
  }
  {
    ondata: None,
    opts: stream_opts,
    input: FixedArray::make(0, b'\x00'),
    input_len: 0,
    input_seen: 0,
    reader: None,
    output: BrotliOutputBuilder::new(stream_opts),
    state: None,
    emitted_len: 0,
    header_read: false,
    finished: false,
    failed: false,
    in_callback: false,
  }
}

///|
/// Set the output callback for a Brotli decompression stream.
pub fn UnbrotliStream::set_ondata(
  self : UnbrotliStream,
  handler : (FixedArray[Byte], Bool) -> Unit,
) -> Unit {
  self.ondata = Some(FbrStreamHandler(handler))
}

///|
fn UnbrotliStream::release_buffers(self : UnbrotliStream) -> Unit {
  self.input = FixedArray::make(0, b'\x00')
  self.input_len = 0
  self.reader = None
  self.state = None
  self.output = BrotliOutputBuilder::new({
    out: None,
    max_output_size: 0,
    max_input_size: 0,
  })
}

///|
/// Push one input chunk into the Brotli decompression stream.
pub fn UnbrotliStream::push(
  self : UnbrotliStream,
  chunk : FixedArray[Byte],
  final_~ : Bool = false,
) -> Unit raise @common.FbrError {
  if self.in_callback {
    raise @common.fbr_err(
      InvalidZipData,
      msg="reentrant push into Brotli stream",
    )
  }
  if self.failed {
    raise @common.fbr_err(
      InvalidZipData,
      msg="Brotli stream is in failed state",
    )
  }
  if self.finished {
    if chunk.length() > 0 {
      raise @common.fbr_err(
        InvalidZipData,
        msg="input after Brotli stream finished",
      )
    }
    return
  }
  errdefer {
    self.failed = true
    self.release_buffers()
  }
  brotli_validate_unbrotli_options(self.opts)
  if chunk.length() > self.opts.max_input_size - self.input_seen {
    raise @common.fbr_err(InvalidZipData, msg="input exceeds max_input_size")
  }
  self.input_seen += chunk.length()
  self.append_input(chunk)
  self.process_available(final_)
}

///|
fn UnbrotliStream::append_input(
  self : UnbrotliStream,
  chunk : FixedArray[Byte],
) -> Unit {
  let add = chunk.length()
  if add == 0 {
    return
  }
  let needed = self.input_len + add
  if needed > self.input.length() {
    let max_cap = @common.max_int_val()
    let mut capacity = self.input.length()
    if capacity < 64 {
      capacity = 64
    }
    while capacity < needed {
      if capacity > max_cap / 2 {
        capacity = needed
        break
      }
      capacity *= 2
    }
    let grown = FixedArray::make(capacity, b'\x00')
    if self.input_len > 0 {
      self.input.blit_to(grown, len=self.input_len, src_offset=0, dst_offset=0)
    }
    self.input = grown
  }
  chunk.blit_to(self.input, len=add, src_offset=0, dst_offset=self.input_len)
  self.input_len = needed
  match self.reader {
    Some(reader) =>
      self.reader = Some(reader.with_buffer(self.input, self.input_len))
    None => ()
  }
}

///|
fn UnbrotliStream::process_available(
  self : UnbrotliStream,
  final_ : Bool,
) -> Unit raise @common.FbrError {
  if !self.header_read {
    let reader = BrotliBitReader::new(self.input, 0, self.input_len)
    try brotli_decode_window_bits(reader) catch {
      FbrError(code=UnexpectedEOF, ..) =>
        if final_ {
          raise @common.fbr_err(UnexpectedEOF)
        } else {
          return
        }
      e => raise e
    } noraise {
      window_bits => {
        brotli_validate_window_bits(window_bits)
        self.header_read = true
        self.reader = Some(reader)
        self.state = Some(BrotliDecoderState::new_with_window_bits(window_bits))
        self.compact_input()
      }
    }
  }
  while !self.finished {
    guard self.reader is Some(reader) else { return }
    guard self.state is Some(state) else { return }
    let trial_reader = reader.clone()
    let trial_state = state.clone()
    // `brotli_decode_next_metablock` only appends bytes at `self.output.len..`
    // and never mutates bytes below `saved_output_len`, so rolling back an
    // incomplete meta-block only needs to restore `self.output.len` in O(1)
    // rather than cloning the entire cumulative output buffer.
    let saved_output_len = self.output.len
    try
      brotli_decode_next_metablock(trial_reader, self.output, trial_state)
    catch {
      FbrError(code=UnexpectedEOF, ..) => {
        self.output.len = saved_output_len
        if final_ {
          raise @common.fbr_err(UnexpectedEOF)
        } else {
          return
        }
      }
      e => {
        self.output.len = saved_output_len
        raise e
      }
    } noraise {
      done => {
        let produced = self.output.len > self.emitted_len
        self.reader = Some(trial_reader)
        self.state = Some(trial_state)
        let pending_chunk = self.take_new_output()
        if done {
          self.finished = true
          self.release_buffers()
          match pending_chunk {
            Some(chunk) => self.invoke_ondata(chunk, true)
            None => if !produced { self.emit_empty_final() }
          }
          return
        }
        self.compact_input()
        match pending_chunk {
          Some(chunk) => self.invoke_ondata(chunk, false)
          None => ()
        }
      }
    }
  }
}

///|
fn UnbrotliStream::take_new_output(self : UnbrotliStream) -> FixedArray[Byte]? {
  let length = self.output.len - self.emitted_len
  if length <= 0 {
    return None
  }
  let start = self.emitted_len
  self.emitted_len = self.output.len
  match self.ondata {
    Some(_) => {
      let chunk = FixedArray::make(length, b'\x00')
      self.output.buf.blit_to(chunk, len=length, src_offset=start, dst_offset=0)
      Some(chunk)
    }
    None => None
  }
}

///|
fn UnbrotliStream::invoke_ondata(
  self : UnbrotliStream,
  chunk : FixedArray[Byte],
  final_ : Bool,
) -> Unit {
  match self.ondata {
    Some(h) => {
      self.in_callback = true
      defer {
        self.in_callback = false
      }
      @common.call_handler(h, chunk, final_)
    }
    None => ()
  }
}

///|
fn UnbrotliStream::emit_empty_final(self : UnbrotliStream) -> Unit {
  if self.ondata is Some(_) {
    self.invoke_ondata(FixedArray::make(0, b'\x00'), true)
  }
}

///|
let unbrotli_stream_compact_threshold : Int32 = 65536

///|
fn UnbrotliStream::compact_input(self : UnbrotliStream) -> Unit {
  guard self.reader is Some(reader) else { return }
  if reader.byte_pos == 0 ||
    (
      reader.byte_pos < self.input_len / 2 &&
      reader.byte_pos < unbrotli_stream_compact_threshold
    ) {
    return
  }
  let remaining = self.input_len - reader.byte_pos
  if remaining == 0 {
    if self.input.length() > unbrotli_stream_compact_threshold {
      self.input = FixedArray::make(0, b'\x00')
    }
    self.input_len = 0
  } else if self.input.length() > unbrotli_stream_compact_threshold &&
    remaining <= self.input.length() / 4 {
    let shrunk = FixedArray::make(remaining, b'\x00')
    self.input.blit_to(
      shrunk,
      len=remaining,
      src_offset=reader.byte_pos,
      dst_offset=0,
    )
    self.input = shrunk
    self.input_len = remaining
  } else {
    self.input.blit_to(
      self.input,
      len=remaining,
      src_offset=reader.byte_pos,
      dst_offset=0,
    )
    self.input_len = remaining
  }
  // Rebase the reader onto the compacted buffer (consumed bytes dropped, so
  // byte_pos restarts at 0) while preserving the partially-filled bit
  // accumulator, whose bits came from the bytes we just discarded.
  let rebased = BrotliBitReader::new(self.input, 0, self.input_len)
  rebased.bit_buf = reader.bit_buf
  rebased.bits_avail = reader.bits_avail
  self.reader = Some(rebased)
}
