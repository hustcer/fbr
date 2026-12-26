///|
let brotli_command_info_table : FixedArray[@brotli.BrotliCommandInfo] = {
  let table = FixedArray::make(
    @brotli.brotli_num_command_symbols,
    @brotli.brotli_build_command_info(0),
  )
  for symbol in 0..<@brotli.brotli_num_command_symbols {
    table[symbol] = @brotli.brotli_build_command_info(symbol)
  }
  table
}
