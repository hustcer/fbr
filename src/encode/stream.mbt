///|
/// Buffering convenience wrapper around `brotli_sync`.
///
/// Input chunks are buffered until the final push, then encoded with
/// `brotli_sync` and emitted through `ondata`. This is not a true incremental
/// Brotli encoder.
pub(all) struct BrotliStream {
  /// Called with compressed data when a final chunk is pushed.
  mut ondata : @common.FbrStreamHandler?
  priv opts : BrotliOptions
  priv mut chunks : Array[FixedArray[Byte]]
  priv mut input_seen : Int32
  priv mut finished : Bool
  priv mut failed : Bool
  priv mut in_callback : Bool
}

///|
/// Create a Brotli compression stream.
pub fn BrotliStream::new(
  opts~ : BrotliOptions = BrotliOptions::default(),
) -> BrotliStream {
  {
    ondata: None,
    opts,
    chunks: [],
    input_seen: 0,
    finished: false,
    failed: false,
    in_callback: false,
  }
}

///|
/// Set the output callback for a Brotli compression stream.
pub fn BrotliStream::set_ondata(
  self : BrotliStream,
  handler : (FixedArray[Byte], Bool) -> Unit,
) -> Unit {
  self.ondata = Some(FbrStreamHandler(handler))
}

///|
fn BrotliStream::fail_and_clear(self : BrotliStream) -> Unit {
  self.failed = true
  self.chunks = []
}

///|
/// Push one input chunk into the Brotli compression stream.
pub fn BrotliStream::push(
  self : BrotliStream,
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
  errdefer self.fail_and_clear()
  brotli_validate_options(self.opts)
  brotli_validate_input_size(self.opts, self.input_seen, chunk.length())
  self.input_seen += chunk.length()
  if !final_ {
    if chunk.length() > 0 {
      let copy = FixedArray::make(chunk.length(), b'\x00')
      chunk.blit_to(copy, len=chunk.length(), src_offset=0, dst_offset=0)
      self.chunks.push(copy)
    }
    return
  }
  let data = if self.chunks.is_empty() {
    chunk
  } else {
    if chunk.length() > 0 {
      self.chunks.push(chunk)
    }
    let combined = @common.concat_chunks(self.chunks)
    self.chunks = []
    combined
  }
  let result = brotli_sync(data, opts=self.opts)
  self.finished = true
  match self.ondata {
    Some(h) => {
      self.in_callback = true
      defer {
        self.in_callback = false
      }
      @common.call_handler(h, result, true)
    }
    None => ()
  }
}
