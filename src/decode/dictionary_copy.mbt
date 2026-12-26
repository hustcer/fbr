///|
/// Resolve a Brotli static-dictionary back-reference into `(word_offset, transform_index)`.
fn brotli_resolve_dictionary_word(
  distance : Int32,
  length : Int32,
  max_distance : Int32,
  output_len : Int32,
) -> (Int32, Int32) raise @common.FbrError {
  if length < @brotli.brotli_dictionary_min_word_length ||
    length > @brotli.brotli_dictionary_max_word_length {
    raise @common.fbr_err(
      BrotliInvalidDistance,
      msg="Brotli dictionary length out of range",
    )
  }
  let size_bits = @brotli.brotli_dictionary_size_bits_by_length[length]
  if size_bits == 0 {
    raise @common.fbr_err(
      BrotliInvalidDistance,
      msg="Brotli dictionary bucket is empty",
    )
  }
  let address = distance - max_distance - 1
  if address < 0 {
    raise @common.fbr_err(
      BrotliInvalidDistance,
      msg="negative Brotli dictionary address",
    )
  }
  let word_mask = (1 << size_bits) - 1
  let word_index = address & word_mask
  let transform_index = address >> size_bits
  if transform_index < 0 || transform_index >= @brotli.brotli_transform_count() {
    raise @common.fbr_err(
      @common.BrotliInvalidTransform,
      msg="Brotli transform index out of range index=\{transform_index} count=\{@brotli.brotli_transform_count()} distance=\{distance} max_distance=\{max_distance} output_len=\{output_len} length=\{length} address=\{address}",
    )
  }
  let offset = @brotli.brotli_dictionary_offsets_by_length[length] +
    word_index * length
  if offset < 0 || offset > @brotli.brotli_dictionary_data.length() - length {
    raise @common.fbr_err(
      BrotliInvalidDistance,
      msg="Brotli dictionary address out of range",
    )
  }
  (offset, transform_index)
}

///|
fn BrotliOutputBuilder::copy_from_dictionary_after_max_distance(
  self : BrotliOutputBuilder,
  distance : Int32,
  length : Int32,
  max_distance : Int32,
  max_output_len? : Int32,
) -> Unit raise @common.FbrError {
  let (offset, transform_index) = brotli_resolve_dictionary_word(
    distance,
    length,
    max_distance,
    self.len,
  )
  self.copy_transformed_dictionary_word(
    offset,
    length,
    transform_index,
    max_output_len?,
  )
}
