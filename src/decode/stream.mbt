///|
priv enum BodySubPhase {
  NeedCommand
  ReadLiterals(Int32)
  NeedDistance
  CopyDistance(Int32, Int32)
}

///|
priv struct BrotliCompressedBodyState {
  header : BrotliCompressedMetablockHeader
  is_last : Bool
  mut literal_blocks : BrotliBlockTracker
  mut command_blocks : BrotliBlockTracker
  mut distance_blocks : BrotliBlockTracker
  single_literal_tree : Bool
  single_literal_block : Bool
  literal_tree0 : FixedArray[Int32]
  command : BrotliCommand
  mut remaining : Int32
  mut sub : BodySubPhase
}

///|
priv enum UnbrotliStreamPhase {
  ReadWindowBits
  ReadMetablockHeader
  SkipMetadata(Int32, Bool)
  CopyUncompressed(Int32, Bool)
  ReadCompressedHeader(Int32, Bool)
  DecodeCompressedBody(BrotliCompressedBodyState)
  VerifyFinalPadding
  Finished
}

///|
/// Incremental sliding-window Brotli decompressor.
///
/// Decodes input chunks incrementally with a resumable state machine and a
/// bounded `1 << window_bits` ring buffer, emitting decoded output through
/// `ondata` as data becomes available (including mid-metablock).
pub(all) struct UnbrotliStream {
  /// Called with decompressed data as output becomes available.
  mut ondata : @common.FbrStreamHandler?
  priv opts : UnbrotliOptions
  priv mut input : FixedArray[Byte]
  priv mut input_len : Int32
  priv mut input_seen : Int32
  priv mut reader : BrotliBitReader?
  priv mut window : BrotliSlidingWindow?
  priv mut state : BrotliDecoderState?
  priv mut phase : UnbrotliStreamPhase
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
    window: None,
    state: None,
    phase: ReadWindowBits,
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
  self.window = None
  self.state = None
  self.phase = Finished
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
    let max_cap = @brotli.max_int_val()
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
fn UnbrotliStream::flush_pending(self : UnbrotliStream) -> Unit {
  guard self.window is Some(window) else { return }
  match window.take_pending(self.ondata is Some(_)) {
    Some(chunk) => self.invoke_ondata(chunk, false)
    None => ()
  }
}

///|
fn UnbrotliStream::finish_stream(self : UnbrotliStream) -> Unit {
  let pending = match self.window {
    Some(window) => window.take_pending(self.ondata is Some(_))
    None => None
  }
  self.finished = true
  self.release_buffers()
  match pending {
    Some(chunk) => self.invoke_ondata(chunk, true)
    None => self.emit_empty_final()
  }
}

///|
fn UnbrotliStream::process_available(
  self : UnbrotliStream,
  final_ : Bool,
) -> Unit raise @common.FbrError {
  while !self.finished {
    match self.phase {
      ReadWindowBits => {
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
            @brotli.brotli_validate_window_bits(window_bits)
            self.reader = Some(reader)
            self.window = Some(
              BrotliSlidingWindow::new(window_bits, self.opts.max_output_size),
            )
            self.state = Some(
              BrotliDecoderState::new_with_window_bits(window_bits),
            )
            self.phase = ReadMetablockHeader
            self.compact_input()
          }
        }
      }
      ReadMetablockHeader => {
        guard self.reader is Some(reader) else { return }
        let trial = reader.clone()
        try brotli_decode_metablock_header(trial) catch {
          FbrError(code=UnexpectedEOF, ..) =>
            if final_ {
              raise @common.fbr_err(UnexpectedEOF)
            } else {
              self.flush_pending()
              self.compact_input()
              return
            }
          e => raise e
        } noraise {
          header => {
            self.reader = Some(trial)
            if header.is_empty {
              self.phase = VerifyFinalPadding
            } else if header.is_metadata {
              trial.align_to_byte()
              self.phase = SkipMetadata(header.length, header.is_last)
            } else if header.is_uncompressed {
              trial.align_to_byte()
              self.phase = CopyUncompressed(header.length, header.is_last)
            } else if header.length == 0 {
              self.phase = if header.is_last {
                VerifyFinalPadding
              } else {
                ReadMetablockHeader
              }
            } else {
              self.phase = ReadCompressedHeader(header.length, header.is_last)
            }
          }
        }
      }
      SkipMetadata(remaining, is_last) => {
        guard self.reader is Some(reader) else { return }
        if remaining == 0 {
          self.phase = if is_last {
            VerifyFinalPadding
          } else {
            ReadMetablockHeader
          }
          continue
        }
        let avail = reader.available_bytes()
        if avail <= 0 {
          if final_ {
            raise @common.fbr_err(
              UnexpectedEOF,
              msg="brotli input ended while skipping bytes",
            )
          }
          self.flush_pending()
          self.compact_input()
          return
        }
        let step = if remaining < avail { remaining } else { avail }
        reader.skip_bytes(step)
        let rem = remaining - step
        if rem > 0 {
          self.phase = SkipMetadata(rem, is_last)
          self.compact_input()
          if final_ {
            raise @common.fbr_err(
              UnexpectedEOF,
              msg="brotli input ended while skipping bytes",
            )
          }
          return
        }
        self.phase = if is_last {
          VerifyFinalPadding
        } else {
          ReadMetablockHeader
        }
        self.compact_input()
      }
      CopyUncompressed(remaining, is_last) => {
        guard self.reader is Some(reader) else { return }
        guard self.window is Some(window) else { return }
        if remaining == 0 {
          if !is_last {
            self.flush_pending()
          }
          self.phase = if is_last {
            VerifyFinalPadding
          } else {
            ReadMetablockHeader
          }
          self.compact_input()
          continue
        }
        let avail = reader.available_bytes()
        if avail <= 0 {
          if final_ {
            raise @common.fbr_err(
              UnexpectedEOF,
              msg="brotli input ended while reading bytes",
            )
          }
          self.flush_pending()
          self.compact_input()
          return
        }
        if window.available_pending_space() <= 0 {
          self.flush_pending()
        }
        let space = window.available_pending_space()
        let max_step = if avail < space { avail } else { space }
        let step = if remaining < max_step { remaining } else { max_step }
        window.write_from_reader(reader, step)
        let rem = remaining - step
        if rem > 0 {
          self.phase = CopyUncompressed(rem, is_last)
          if window.available_pending_space() <= 0 {
            self.flush_pending()
          }
        } else {
          if !is_last {
            self.flush_pending()
          }
          self.phase = if is_last {
            VerifyFinalPadding
          } else {
            ReadMetablockHeader
          }
          self.compact_input()
        }
      }
      ReadCompressedHeader(length, is_last) => {
        guard self.reader is Some(reader) else { return }
        let trial = reader.clone()
        try brotli_read_compressed_metablock_header(trial) catch {
          FbrError(code=UnexpectedEOF, ..) =>
            if final_ {
              raise @common.fbr_err(UnexpectedEOF)
            } else {
              self.flush_pending()
              self.compact_input()
              return
            }
          e => raise e
        } noraise {
          header => {
            self.reader = Some(trial)
            let literal_blocks = BrotliBlockTracker::new_with_length(
              header.literal_block.num_types,
              header.literal_block.first_length,
            )
            let command_blocks = BrotliBlockTracker::new_with_length(
              header.command_block.num_types,
              header.command_block.first_length,
            )
            let distance_blocks = BrotliBlockTracker::new_with_length(
              header.distance_block.num_types,
              header.distance_block.first_length,
            )
            let single_literal_tree = header.literal_context_map.num_trees == 1
            let literal_tree0 = header.literal_trees.tree(0)
            let single_literal_block = single_literal_tree &&
              header.literal_block.num_types == 1
            let body : BrotliCompressedBodyState = {
              header,
              is_last,
              literal_blocks,
              command_blocks,
              distance_blocks,
              single_literal_tree,
              single_literal_block,
              literal_tree0,
              command: {
                insert_length: 0,
                copy_length: 0,
                distance_code: 0,
                distance_context: 0,
              },
              remaining: length,
              sub: NeedCommand,
            }
            self.phase = DecodeCompressedBody(body)
            self.compact_input()
          }
        }
      }
      DecodeCompressedBody(body) => {
        let need_more = self.step_compressed_body(body)
        if need_more {
          if final_ {
            raise @common.fbr_err(UnexpectedEOF)
          }
          self.flush_pending()
          self.compact_input()
          return
        }
        if !body.is_last {
          self.flush_pending()
        }
        self.phase = if body.is_last {
          VerifyFinalPadding
        } else {
          ReadMetablockHeader
        }
        self.compact_input()
      }
      VerifyFinalPadding => {
        guard self.reader is Some(reader) else { return }
        reader.expect_final_padding_zero()
        self.finish_stream()
        return
      }
      Finished => return
    }
  }
}

///|
fn decode_one_stream_literal(
  body : BrotliCompressedBodyState,
  reader : BrotliBitReader,
  window : BrotliSlidingWindow,
) -> Int32 raise @common.FbrError {
  let header = body.header
  if body.single_literal_block {
    brotli_read_symbol(
      reader,
      body.literal_tree0,
      @brotli.brotli_huffman_table_bits,
    )
  } else if body.single_literal_tree {
    body.literal_blocks.ensure_ready(reader, header.literal_block)
    let sym = brotli_read_symbol(
      reader,
      body.literal_tree0,
      @brotli.brotli_huffman_table_bits,
    )
    body.literal_blocks.remaining -= 1
    sym
  } else {
    body.literal_blocks.ensure_ready(reader, header.literal_block)
    let ct = body.literal_blocks.current_type
    let ctx = @brotli.brotli_literal_context_id(
      header.context_modes[ct].to_int(),
      window.prev_byte_1(),
      window.prev_byte_2(),
    )
    let tree_idx = header.literal_context_map.map[(
      ct << @brotli.brotli_literal_context_bits
    ) +
    ctx].to_int()
    let sym = brotli_read_symbol(
      reader,
      header.literal_trees.tree(tree_idx),
      @brotli.brotli_huffman_table_bits,
    )
    body.literal_blocks.remaining -= 1
    sym
  }
}

///|
/// Advance decoding of an active compressed meta-block until either the
/// meta-block finishes (`false`) or more compressed input is required (`true`).
fn UnbrotliStream::step_compressed_body(
  self : UnbrotliStream,
  body : BrotliCompressedBodyState,
) -> Bool raise @common.FbrError {
  guard self.reader is Some(reader) else { return true }
  guard self.window is Some(window) else { return true }
  guard self.state is Some(state) else { return true }
  let header = body.header
  while body.remaining > 0 {
    match body.sub {
      NeedCommand => {
        let saved_reader = reader.clone()
        let saved_cmd = body.command_blocks.clone()
        try {
          body.command_blocks.ensure_ready(reader, header.command_block)
          body.command.read_into(
            reader,
            header.command_trees.tree(body.command_blocks.current_type),
          )
        } catch {
          FbrError(code=UnexpectedEOF, ..) => {
            self.reader = Some(saved_reader)
            body.command_blocks = saved_cmd
            return true
          }
          e => raise e
        } noraise {
          _ => {
            body.command_blocks.remaining -= 1
            if body.command.insert_length > body.remaining {
              raise @common.fbr_err(
                BrotliInvalidMetablock,
                msg="Brotli insert length exceeds meta-block",
              )
            }
            window.check_output_limit(body.command.insert_length)
            if body.command.insert_length > 0 {
              body.sub = ReadLiterals(body.command.insert_length)
            } else {
              body.sub = NeedDistance
            }
          }
        }
      }
      ReadLiterals(insert_rem) => {
        let mut lit_rem = insert_rem
        while lit_rem > 0 {
          if window.available_pending_space() <= 0 {
            body.sub = ReadLiterals(lit_rem)
            self.flush_pending()
          }
          // When at least 10 raw bytes remain in the input buffer, a single
          // literal (at most 15-bit Huffman + 15-bit block type + 15-bit block
          // len + 24-bit extra = 69 bits) cannot hit UnexpectedEOF, so skip
          // the per-literal checkpoint clone on the hot path.
          let literal = if reader.byte_end - reader.byte_pos >= 10 {
            decode_one_stream_literal(body, reader, window)
          } else {
            let saved_reader = reader.clone()
            let saved_lit = body.literal_blocks.clone()
            decode_one_stream_literal(body, reader, window) catch {
              FbrError(code=UnexpectedEOF, ..) => {
                self.reader = Some(saved_reader)
                body.literal_blocks = saved_lit
                body.sub = ReadLiterals(lit_rem)
                return true
              }
              e => raise e
            }
          }
          if literal < 0 || literal > 255 {
            raise @common.fbr_err(
              BrotliInvalidMetablock,
              msg="Brotli literal out of byte range",
            )
          }
          window.write_byte(literal.to_byte())
          body.remaining -= 1
          lit_rem -= 1
        }
        if body.remaining == 0 {
          body.sub = NeedCommand
          return false
        }
        body.sub = NeedDistance
      }
      NeedDistance => {
        let distance = if body.command.distance_code >= 0 {
          brotli_take_short_code_validated(
            state.distance_ring,
            body.command.distance_code,
          )
        } else {
          let saved_reader = reader.clone()
          let saved_dist = body.distance_blocks.clone()
          let saved_ring = state.distance_ring.clone()
          try {
            body.distance_blocks.ensure_ready(reader, header.distance_block)
            let distance_tree_index = brotli_context_map_tree_index(
              header.distance_context_map,
              body.distance_blocks.current_type,
              @brotli.brotli_distance_context_bits,
              body.command.distance_context,
            )
            let distance_tree = header.distance_trees.tree(distance_tree_index)
            let dist = brotli_read_distance(
              reader,
              distance_tree,
              state.distance_ring,
              header.distance_postfix_bits,
              header.num_direct_distance_codes,
            )
            body.distance_blocks.remaining -= 1
            dist
          } catch {
            FbrError(code=UnexpectedEOF, ..) => {
              self.reader = Some(saved_reader)
              body.distance_blocks = saved_dist
              self.state = Some({
                distance_ring: saved_ring,
                max_backward_distance: state.max_backward_distance,
              })
              return true
            }
            e => raise e
          }
        }
        let max_distance = state.max_distance(window.total_output)
        if distance <= max_distance {
          if body.command.copy_length > body.remaining {
            raise @common.fbr_err(
              BrotliInvalidMetablock,
              msg="Brotli copy length exceeds meta-block",
            )
          }
          window.check_output_limit(body.command.copy_length)
          state.distance_ring.record(distance)
          body.sub = CopyDistance(distance, body.command.copy_length)
        } else {
          state.distance_ring.compensate_dictionary_copy()
          if window.available_pending_space() < 64 {
            self.flush_pending()
          }
          let copied = window.copy_from_dictionary_after_max_distance(
            distance,
            body.command.copy_length,
            max_distance,
            body.remaining,
          )
          if copied > body.remaining {
            raise @common.fbr_err(
              BrotliInvalidMetablock,
              msg="Brotli copy length exceeds meta-block",
            )
          }
          body.remaining -= copied
          body.sub = NeedCommand
        }
      }
      CopyDistance(distance, copy_rem_init) => {
        let mut copy_rem = copy_rem_init
        while copy_rem > 0 {
          if window.available_pending_space() <= 0 {
            body.sub = CopyDistance(distance, copy_rem)
            self.flush_pending()
          }
          let space = window.available_pending_space()
          let step = if copy_rem < space { copy_rem } else { space }
          window.copy_from_distance_chunk(distance, step)
          body.remaining -= step
          copy_rem -= step
        }
        body.sub = NeedCommand
      }
    }
  }
  false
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
  let rebased = BrotliBitReader::new(self.input, 0, self.input_len)
  rebased.bit_buf = reader.bit_buf
  rebased.bits_avail = reader.bits_avail
  self.reader = Some(rebased)
}
