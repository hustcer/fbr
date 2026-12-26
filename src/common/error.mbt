///|
/// Error categories reported by Brotli operations.
///
/// The public decode/encode APIs raise `FbrError` with one of these codes. The
/// code is intended for programmatic handling while the message gives a
/// human-readable explanation.
#derive(Eq, Debug)
pub(all) enum FbrErrorCode {
  /// The input ended before the stream could be fully decoded.
  UnexpectedEOF
  /// Byte data could not be decoded as valid UTF-8.
  InvalidUTF8
  /// Input or output violates a configured safety limit (size cap, unsupported
  /// option value, or otherwise malformed/oversized input).
  InvalidZipData
  /// Brotli window-bits field is out of range or reserved.
  BrotliInvalidWindowBits
  /// Brotli meta-block header is malformed.
  BrotliInvalidMetablock
  /// Brotli Huffman code tree could not be built from declared lengths.
  BrotliInvalidHuffman
  /// Brotli context map encoding is invalid.
  BrotliInvalidContextMap
  /// Brotli distance code references a position outside the window.
  BrotliInvalidDistance
  /// Brotli transform index is out of range.
  BrotliInvalidTransform
  /// Brotli shared-dictionary APIs are not supported.
  BrotliDictionaryNotSupported
  /// Brotli stream uses the large-window extension that is not supported.
  BrotliLargeWindowNotSupported
  /// Brotli stream contains a reserved bit or pattern.
  BrotliReserved
  /// Brotli padding bits at end of stream are non-zero.
  BrotliInvalidPadding
}

///|
pub extend FbrErrorCode with Eq::{equal, not_equal}

///|
pub extend FbrErrorCode with Debug::{to_repr}

///|
pub extend FbrErrorCode with Show::{output, to_string}

///|
/// Write the symbolic error-code name, such as `"BrotliInvalidHuffman"`.
pub impl Show for FbrErrorCode with fn output(self, logger) {
  match self {
    UnexpectedEOF => logger.write_string("UnexpectedEOF")
    InvalidUTF8 => logger.write_string("InvalidUTF8")
    InvalidZipData => logger.write_string("InvalidZipData")
    BrotliInvalidWindowBits => logger.write_string("BrotliInvalidWindowBits")
    BrotliInvalidMetablock => logger.write_string("BrotliInvalidMetablock")
    BrotliInvalidHuffman => logger.write_string("BrotliInvalidHuffman")
    BrotliInvalidContextMap => logger.write_string("BrotliInvalidContextMap")
    BrotliInvalidDistance => logger.write_string("BrotliInvalidDistance")
    BrotliInvalidTransform => logger.write_string("BrotliInvalidTransform")
    BrotliDictionaryNotSupported =>
      logger.write_string("BrotliDictionaryNotSupported")
    BrotliLargeWindowNotSupported =>
      logger.write_string("BrotliLargeWindowNotSupported")
    BrotliReserved => logger.write_string("BrotliReserved")
    BrotliInvalidPadding => logger.write_string("BrotliInvalidPadding")
  }
}

///|
fn default_error_message(code : FbrErrorCode) -> String {
  match code {
    UnexpectedEOF => "unexpected EOF"
    InvalidUTF8 => "invalid UTF-8 data"
    InvalidZipData => "invalid input data"
    BrotliInvalidWindowBits => "invalid Brotli window bits"
    BrotliInvalidMetablock => "invalid Brotli meta-block"
    BrotliInvalidHuffman => "invalid Brotli Huffman tree"
    BrotliInvalidContextMap => "invalid Brotli context map"
    BrotliInvalidDistance => "invalid Brotli distance"
    BrotliInvalidTransform => "invalid Brotli transform"
    BrotliDictionaryNotSupported => "Brotli shared dictionary not supported"
    BrotliLargeWindowNotSupported => "Brotli large window not supported"
    BrotliReserved => "reserved Brotli bit pattern"
    BrotliInvalidPadding => "invalid Brotli padding"
  }
}

///|
/// Error raised by Brotli decoding, decompression, and encoding APIs.
///
/// `code` is stable enough for branching in callers. `message` may include
/// additional context such as the failed format check.
#derive(Eq, Debug)
pub(all) suberror FbrError {
  FbrError(code~ : FbrErrorCode, message~ : String)
}

///|
pub extend FbrError with Eq::{equal, not_equal}

///|
pub extend FbrError with Debug::{to_repr}

///|
pub extend FbrError with Show::{output, to_string}

///|
/// Format an `FbrError` as `FbrError(<Code>: <message>)`.
pub impl Show for FbrError with fn output(self, logger) {
  match self {
    FbrError(code~, message~) => {
      logger.write_string("FbrError(")
      Show::output(code, logger)
      if message != "" {
        logger.write_string(": ")
        logger.write_string(message)
      }
      logger.write_string(")")
    }
  }
}

///|
pub fn fbr_error_code_to_int(code : FbrErrorCode) -> Int32 {
  match code {
    UnexpectedEOF => 0
    InvalidUTF8 => 1
    InvalidZipData => 2
    BrotliInvalidWindowBits => 3
    BrotliInvalidMetablock => 4
    BrotliInvalidHuffman => 5
    BrotliInvalidContextMap => 6
    BrotliInvalidDistance => 7
    BrotliInvalidTransform => 8
    BrotliDictionaryNotSupported => 9
    BrotliLargeWindowNotSupported => 10
    BrotliReserved => 11
    BrotliInvalidPadding => 12
  }
}

///|
pub fn fbr_err(code : FbrErrorCode, msg~ : String = "") -> FbrError {
  let message = if msg != "" { msg } else { default_error_message(code) }
  FbrError(code~, message~)
}
