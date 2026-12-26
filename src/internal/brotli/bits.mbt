///|
/// Get end of byte boundary
pub fn shft(p : Int32) -> Int32 {
  (p + 7) / 8
}

///|
/// Largest positive Int value, used to clamp capacity math before allocation
pub fn max_int_val() -> Int32 {
  ((-1).reinterpret_as_uint() >> 1).reinterpret_as_int()
}

///|
/// Slice a FixedArray (copy)
pub fn slc(
  v : FixedArray[Byte],
  s : Int32,
  e~ : Int32 = v.length(),
) -> FixedArray[Byte] {
  let start = if s < 0 { 0 } else { s }
  let end = if e > v.length() { v.length() } else { e }
  let len = end - start
  if len <= 0 {
    return FixedArray::make(0, b'\x00')
  }
  let result = FixedArray::make(len, b'\x00')
  v.blit_to(result, len~, src_offset=start, dst_offset=0)
  result
}

///|
/// Trim buffer to actual length (avoid copy if already exact size)
pub fn trim_buf(buf : FixedArray[Byte], len : Int32) -> FixedArray[Byte] {
  if len < buf.length() {
    slc(buf, 0, e=len)
  } else {
    buf
  }
}

///|
/// Concatenate byte chunks into a single contiguous FixedArray.
pub fn concat_chunks(chunks : Array[FixedArray[Byte]]) -> FixedArray[Byte] {
  let mut total = 0
  for i in 0..<chunks.length() {
    total += chunks[i].length()
  }
  let data = FixedArray::make(total, b'\x00')
  let mut offset = 0
  for i in 0..<chunks.length() {
    let c = chunks[i]
    c.blit_to(data, len=c.length(), src_offset=0, dst_offset=offset)
    offset += c.length()
  }
  data
}
