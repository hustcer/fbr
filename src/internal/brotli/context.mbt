///|
pub fn brotli_literal_context_id(
  mode : Int32,
  previous_byte_1 : Int32,
  previous_byte_2 : Int32,
) -> Int32 {
  let p1 = previous_byte_1 & 0xff
  let p2 = previous_byte_2 & 0xff
  match mode & 3 {
    0 => p1 & 0x3f
    1 => p1 >> 2
    2 => brotli_utf8_lut1[p1].to_int() | brotli_utf8_lut2[p2].to_int()
    _ => brotli_signed_lut1[p1].to_int() | brotli_signed_lut2[p2].to_int()
  }
}
