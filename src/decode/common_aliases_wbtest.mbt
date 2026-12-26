///|
type FbrErrorCode = @common.FbrErrorCode

///|
type FbrError = @common.FbrError

///|
type BrotliDistanceRing = @brotli.BrotliDistanceRing

///|
let default_max_input_size = @common.default_max_input_size

///|
let default_max_output_size = @common.default_max_output_size

///|
let brotli_block_size_cap = @brotli.brotli_block_size_cap

///|
let brotli_huffman_table_bits = @brotli.brotli_huffman_table_bits

///|
let brotli_num_literal_symbols = @brotli.brotli_num_literal_symbols

///|
let brotli_num_command_symbols = @brotli.brotli_num_command_symbols

///|
let brotli_num_block_length_symbols = @brotli.brotli_num_block_length_symbols

///|
let brotli_literal_context_bits = @brotli.brotli_literal_context_bits

///|
let brotli_distance_context_bits = @brotli.brotli_distance_context_bits

///|
fn fbr_err(code : FbrErrorCode, msg~ : String = "") -> FbrError {
  @common.fbr_err(code, msg~)
}

///|
fn trim_buf(data : FixedArray[Byte], len : Int32) -> FixedArray[Byte] {
  @brotli.trim_buf(data, len)
}

///|
fn brotli_build_huffman_table(
  lengths : FixedArray[Byte],
  alphabet_size : Int32,
  root_bits : Int32,
) -> FixedArray[Int32] raise FbrError {
  @brotli.brotli_build_huffman_table(lengths, alphabet_size, root_bits)
}

///|
fn brotli_distance_alphabet_size(
  postfix_bits : Int32,
  direct_codes : Int32,
  max_distance_bits : Int32,
) -> Int32 {
  @brotli.brotli_distance_alphabet_size(
    postfix_bits, direct_codes, max_distance_bits,
  )
}

///|
fn brotli_command_info(
  symbol : Int32,
) -> @brotli.BrotliCommandInfo raise FbrError {
  if symbol < 0 || symbol >= @brotli.brotli_num_command_symbols {
    raise @common.fbr_err(
      BrotliInvalidMetablock,
      msg="invalid Brotli command symbol",
    )
  }
  brotli_command_info_table[symbol]
}

///|
fn brotli_distance_ring_slot(code : Int32) -> Int32 {
  @brotli.brotli_distance_ring_slot(code)
}

///|
fn brotli_distance_extra_bits(
  code : Int32,
  postfix_bits : Int32,
  direct_codes : Int32,
) -> Int32 raise FbrError {
  @brotli.brotli_distance_extra_bits(code, postfix_bits, direct_codes)
}

///|
fn brotli_distance_offset(
  code : Int32,
  postfix_bits : Int32,
  direct_codes : Int32,
) -> Int32 raise FbrError {
  @brotli.brotli_distance_offset(code, postfix_bits, direct_codes)
}

///|
fn brotli_literal_context_id(
  mode : Int32,
  previous_byte : Int32,
  previous_byte2 : Int32,
) -> Int32 {
  @brotli.brotli_literal_context_id(mode, previous_byte, previous_byte2)
}

///|
fn brotli_validate_window_bits(window_bits : Int32) -> Unit raise FbrError {
  @brotli.brotli_validate_window_bits(window_bits)
}

///|
fn brotli_transform_count() -> Int32 {
  @brotli.brotli_transform_count()
}
