///|
pub(all) struct BrotliCommandInfo {
  insert_len_extra_bits : Int32
  copy_len_extra_bits : Int32
  distance_code : Int32
  distance_context : Int32
  insert_len_offset : Int32
  copy_len_offset : Int32
}

///|
pub let brotli_insert_length_extra_bits : ReadOnlyArray[Int32] = [
  0, 0, 0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 7, 8, 9, 10, 12, 14, 24,
]

///|
pub let brotli_copy_length_extra_bits : ReadOnlyArray[Int32] = [
  0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 7, 8, 9, 10, 24,
]

///|
pub let brotli_command_cell_pos : ReadOnlyArray[Int32] = [
  0, 1, 0, 1, 8, 9, 2, 16, 10, 17, 18,
]

///|
pub fn brotli_prefix_offset(
  extra_bits : ReadOnlyArray[Int32],
  code : Int32,
  initial : Int32,
) -> Int32 {
  let mut offset = initial
  for i in 0..<code {
    offset += 1 << extra_bits[i]
  }
  offset
}

///|
pub fn brotli_build_command_info(symbol : Int32) -> BrotliCommandInfo {
  let cell_index = symbol >> 6
  let cell_pos = brotli_command_cell_pos[cell_index]
  let copy_code = ((cell_pos << 3) & 0x18) + (symbol & 0x7)
  let insert_code = (cell_pos & 0x18) + ((symbol >> 3) & 0x7)
  let copy_len_offset = brotli_prefix_offset(
    brotli_copy_length_extra_bits, copy_code, 2,
  )
  {
    insert_len_extra_bits: brotli_insert_length_extra_bits[insert_code],
    copy_len_extra_bits: brotli_copy_length_extra_bits[copy_code],
    distance_code: if cell_index >= 2 {
      -1
    } else {
      0
    },
    distance_context: if copy_len_offset > 4 {
      3
    } else {
      copy_len_offset - 2
    },
    insert_len_offset: brotli_prefix_offset(
      brotli_insert_length_extra_bits, insert_code, 0,
    ),
    copy_len_offset,
  }
}
