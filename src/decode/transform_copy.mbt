///|
priv struct BrotliResolvedTransform {
  prefix_offset : Int32
  prefix_length : Int32
  source_offset : Int32
  source_length : Int32
  suffix_offset : Int32
  suffix_length : Int32
  transform_type : Int32
  total_length : Int32
}

///|
fn brotli_resolve_dictionary_transform(
  word_offset : Int32,
  word_length : Int32,
  transform_index : Int32,
  max_output_len? : Int32,
) -> BrotliResolvedTransform raise @common.FbrError {
  if transform_index < 0 || transform_index >= @brotli.brotli_transform_count() {
    raise @common.fbr_err(
      BrotliInvalidTransform,
      msg="Brotli transform index out of range",
    )
  }
  let triplet_offset = transform_index * 3
  let prefix_id = @brotli.brotli_transform_triplets[triplet_offset].to_int()
  let transform_type = @brotli.brotli_transform_triplets[triplet_offset + 1].to_int()
  let suffix_id = @brotli.brotli_transform_triplets[triplet_offset + 2].to_int()
  if transform_type == @brotli.brotli_transform_shift_first ||
    transform_type == @brotli.brotli_transform_shift_all {
    raise @common.fbr_err(
      BrotliInvalidTransform,
      msg="Brotli shift transform is not supported",
    )
  }
  let prefix_offset = @brotli.brotli_transform_string_offset(prefix_id)
  let prefix_length = @brotli.brotli_transform_string_length(prefix_id)
  let suffix_offset = @brotli.brotli_transform_string_offset(suffix_id)
  let suffix_length = @brotli.brotli_transform_string_length(suffix_id)
  let mut source_offset = word_offset
  let mut source_length = word_length
  if transform_type <= @brotli.brotli_transform_omit_last_9 {
    source_length -= transform_type
  } else if transform_type >= @brotli.brotli_transform_omit_first_1 &&
    transform_type <= @brotli.brotli_transform_omit_first_9 {
    let skip = transform_type - (@brotli.brotli_transform_omit_first_1 - 1)
    source_offset += skip
    source_length -= skip
  } else if transform_type != @brotli.brotli_transform_uppercase_first &&
    transform_type != @brotli.brotli_transform_uppercase_all &&
    transform_type != @brotli.brotli_transform_identity {
    raise @common.fbr_err(
      @common.BrotliInvalidTransform,
      msg="unknown Brotli transform",
    )
  }
  // RFC 7932 §8: OmitFirstk / OmitLastk produce the empty string when
  // k exceeds the dictionary word length (prefix and suffix are still emitted).
  if source_length < 0 {
    source_length = 0
  }
  let total_length = prefix_length + source_length + suffix_length
  if max_output_len is Some(limit) && total_length > limit {
    raise @common.fbr_err(
      BrotliInvalidMetablock,
      msg="Brotli copy length exceeds meta-block",
    )
  }
  {
    prefix_offset,
    prefix_length,
    source_offset,
    source_length,
    suffix_offset,
    suffix_length,
    transform_type,
    total_length,
  }
}

///|
fn brotli_blit_transformed_dictionary_word(
  dst : FixedArray[Byte],
  dst_offset : Int32,
  resolved : BrotliResolvedTransform,
) -> Unit {
  let mut pos = dst_offset
  if resolved.prefix_length > 0 {
    dst.blit_from_bytes(
      pos,
      @brotli.brotli_transform_prefix_suffix,
      resolved.prefix_offset + 1,
      resolved.prefix_length,
    )
    pos += resolved.prefix_length
  }
  let word_output_offset = pos
  if resolved.source_length > 0 {
    dst.blit_from_bytes(
      pos,
      @brotli.brotli_dictionary_data,
      resolved.source_offset,
      resolved.source_length,
    )
    pos += resolved.source_length
    if resolved.transform_type == @brotli.brotli_transform_uppercase_first {
      @brotli.brotli_uppercase_first(
        dst,
        word_output_offset,
        resolved.source_length,
      )
    } else if resolved.transform_type == @brotli.brotli_transform_uppercase_all {
      @brotli.brotli_uppercase_all(
        dst,
        word_output_offset,
        resolved.source_length,
      )
    }
  }
  if resolved.suffix_length > 0 {
    dst.blit_from_bytes(
      pos,
      @brotli.brotli_transform_prefix_suffix,
      resolved.suffix_offset + 1,
      resolved.suffix_length,
    )
  }
}

///|
fn BrotliOutputBuilder::copy_transformed_dictionary_word(
  self : BrotliOutputBuilder,
  word_offset : Int32,
  word_length : Int32,
  transform_index : Int32,
  max_output_len? : Int32,
) -> Unit raise @common.FbrError {
  let resolved = brotli_resolve_dictionary_transform(
    word_offset,
    word_length,
    transform_index,
    max_output_len?,
  )
  self.ensure(resolved.total_length)
  brotli_blit_transformed_dictionary_word(self.buf, self.len, resolved)
  self.len += resolved.total_length
}
