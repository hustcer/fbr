///|
priv struct BrotliHuffmanTreeGroup {
  trees : Array[FixedArray[Int32]]
}

///|
fn BrotliHuffmanTreeGroup::tree(
  self : BrotliHuffmanTreeGroup,
  index : Int32,
) -> FixedArray[Int32] {
  self.trees[index]
}

///|
fn brotli_read_huffman_tree_group(
  reader : BrotliBitReader,
  alphabet_size_max : Int32,
  alphabet_size_limit : Int32,
  num_trees : Int32,
  root_bits : Int32,
) -> BrotliHuffmanTreeGroup raise @common.FbrError {
  if num_trees < 1 {
    raise @common.fbr_err(
      BrotliInvalidHuffman,
      msg="empty Brotli Huffman tree group",
    )
  }
  if alphabet_size_limit < 1 || alphabet_size_max < alphabet_size_limit {
    raise @common.fbr_err(
      BrotliInvalidHuffman,
      msg="invalid Brotli Huffman tree group alphabet",
    )
  }
  let trees : Array[FixedArray[Int32]] = []
  for _ in 0..<num_trees {
    trees.push(
      brotli_read_huffman_code(
        reader, alphabet_size_max, alphabet_size_limit, root_bits,
      ),
    )
  }
  { trees, }
}
