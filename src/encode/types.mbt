///|
/// Options for Brotli compression.
///
/// `quality` follows Brotli's 0-11 scale. All standard quality levels are
/// accepted by the current encoder backend. `window_bits` controls the
/// advertised Brotli window and must stay within the standard RFC 7932 range 10
/// through 24. `max_input_size` caps the sync API input before encoder
/// allocation; q=10 and q=11 apply an additional 256 MiB safety cap for the
/// suffix-tree/optimal-parse backend.
#derive(Eq, Debug)
pub(all) struct BrotliOptions {
  /// Compression quality, from 0 (fastest) to 11 (maximum compression).
  quality : Int32
  /// Standard Brotli window size in bits, from 10 to 24.
  window_bits : Int32
  /// Maximum allowed uncompressed input size.
  max_input_size : Int32
}

///|
pub extend BrotliOptions with Eq::{equal, not_equal}

///|
pub extend BrotliOptions with Debug::{to_repr}

///|
/// Return the default Brotli compression options.
pub fn BrotliOptions::default() -> BrotliOptions {
  {
    quality: 11,
    window_bits: 22,
    max_input_size: @common.default_max_input_size,
  }
}
