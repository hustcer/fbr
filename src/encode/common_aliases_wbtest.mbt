///|
type FbrErrorCode = @common.FbrErrorCode

///|
type FbrError = @common.FbrError

///|
let default_max_input_size = @common.default_max_input_size

///|
let brotli_max_metablock_bytes = @common.brotli_max_metablock_bytes

///|
let brotli_dictionary_size_bits_by_length = @common.brotli_dictionary_size_bits_by_length

///|
fn brotli_literal_context_id(
  mode : Int32,
  previous_byte : Int32,
  previous_byte2 : Int32,
) -> Int32 raise FbrError {
  @common.brotli_literal_context_id(mode, previous_byte, previous_byte2)
}
