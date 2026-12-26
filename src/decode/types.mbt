///|
/// Options for Brotli decompression.
///
/// `out` lets callers provide a reusable output buffer. The buffer must fit the
/// full decompressed payload when supplied. The Brotli decoder may allocate a
/// ring buffer up to `1 << window_bits` from the stream header; the default
/// `max_output_size` still caps the final output returned by the sync API.
#derive(Eq, Debug)
pub(all) struct UnbrotliOptions {
  /// Optional pre-allocated output buffer; when supplied, it must fit the full output.
  out : FixedArray[Byte]?
  /// Maximum allowed uncompressed output size.
  max_output_size : Int32
  /// Maximum allowed compressed input size.
  max_input_size : Int32
}

///|
pub extend UnbrotliOptions with Eq::{equal, not_equal}

///|
pub extend UnbrotliOptions with Debug::{to_repr}

///|
/// Return the default Brotli decompression options.
pub fn UnbrotliOptions::default() -> UnbrotliOptions {
  {
    out: None,
    max_output_size: @common.default_max_output_size,
    max_input_size: @common.default_max_input_size,
  }
}
