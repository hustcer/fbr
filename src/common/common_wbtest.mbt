///|
test "brotli error codes show stable names" {
  inspect(BrotliInvalidWindowBits, content="BrotliInvalidWindowBits")
  inspect(BrotliInvalidMetablock, content="BrotliInvalidMetablock")
  inspect(BrotliInvalidPadding, content="BrotliInvalidPadding")
}

///|
test "public Brotli error-code mapping stays aligned with default messages" {
  let codes : Array[FbrErrorCode] = [
    UnexpectedEOF,
    InvalidUTF8,
    InvalidZipData,
    BrotliInvalidWindowBits,
    BrotliInvalidMetablock,
    BrotliInvalidHuffman,
    BrotliInvalidContextMap,
    BrotliInvalidDistance,
    BrotliInvalidTransform,
    BrotliDictionaryNotSupported,
    BrotliLargeWindowNotSupported,
    BrotliReserved,
    BrotliInvalidPadding,
  ]
  let names : Array[String] = [
    "UnexpectedEOF", "InvalidUTF8", "InvalidZipData", "BrotliInvalidWindowBits",
    "BrotliInvalidMetablock", "BrotliInvalidHuffman", "BrotliInvalidContextMap",
    "BrotliInvalidDistance", "BrotliInvalidTransform", "BrotliDictionaryNotSupported",
    "BrotliLargeWindowNotSupported", "BrotliReserved", "BrotliInvalidPadding",
  ]
  for i in 0..<codes.length() {
    inspect(codes[i], content=names[i])
    assert_eq(fbr_error_code_to_int(codes[i]), i)
    guard fbr_err(codes[i]) is FbrError(code~, message~)
    assert_eq(code, codes[i])
    assert_eq(message, default_error_message(codes[i]))
  }
}

///|
test "FbrError supports Eq, Show, and Debug" {
  let err1 = fbr_err(BrotliInvalidHuffman, msg="bad tree")
  let err2 = fbr_err(BrotliInvalidHuffman, msg="bad tree")
  let err3 = fbr_err(BrotliInvalidHuffman, msg="other")
  let err4 = fbr_err(UnexpectedEOF)
  assert_eq(err1, err2)
  assert_true(err1 != err3)
  assert_true(err1 != err4)
  inspect(err1, content="FbrError(BrotliInvalidHuffman: bad tree)")
  inspect(err4, content="FbrError(UnexpectedEOF: unexpected EOF)")
  let empty_msg = FbrError(code=BrotliReserved, message="")
  inspect(empty_msg, content="FbrError(BrotliReserved)")
  assert_true(Debug::to_repr(err1).to_string().contains("BrotliInvalidHuffman"))
}

///|
test "FbrStreamHandler forwards data and final flag" {
  let mut seen_len = -1
  let mut seen_final = false
  let handler = FbrStreamHandler((chunk, is_final) => {
    seen_len = chunk.length()
    seen_final = is_final
  })
  call_handler(handler, [1, 2, 3], true)
  assert_eq(seen_len, 3)
  assert_true(seen_final)
}
