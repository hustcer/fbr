///|
test "hash and cache matches enforce the inclusive backward window boundary" {
  let position = 1200
  let config3 = brotli_natural_hash_config_for_quality(3, window_bits=10)
  for config in [config3, brotli_four_byte_hash_config(config3)] {
    for copy_length in 6..<=9 {
      for distance in [1008, 1009] {
        let candidate = position - distance
        let data = FixedArray::make(position + copy_length + 1, b'\xff')
        for i in 0..<copy_length {
          data[candidate + i] = (i + 1).to_byte()
          data[position + i] = data[candidate + i]
        }
        data[position + copy_length] = b'\x00'
        // Exercise the chain and the cache independently, so either path
        // forgetting the window constraint fails this test.
        for from_cache in [false, true] {
          let previous = FixedArray::make(data.length(), -1)
          let cache = FixedArray::make(4, if from_cache { distance } else { 0 })
          if !from_cache {
            previous[position] = candidate
          }
          let (length, found_distance) = brotli_longest_previous_hash_match_with_cache(
            data, previous, position, config, cache,
          )
          let lengths : Array[Int32] = []
          let distances : Array[Int32] = []
          brotli_bounded_previous_hash_matches_flat(
            data, previous, position, config, cache, lengths, distances,
          )
          if distance == 1008 {
            assert_eq(length, copy_length)
            assert_eq(found_distance, distance)
            assert_eq(lengths.length(), 1)
            assert_eq(lengths[0], copy_length)
            assert_eq(distances[0], distance)
          } else {
            assert_eq(length, 0)
            assert_eq(found_distance, 0)
            assert_eq(lengths.length(), 0)
          }
        }
      }
    }
  }
}

///|
test "suffix matches skip expired equal roots and retain in-window descendants" {
  let config = brotli_bounded_shortest_path_config(
    brotli_four_byte_hash_config(
      brotli_high_quality_hash_config_for_quality(11, window_bits=10),
    ),
  )
  // Identical suffix prefixes compare equal at the match-length bound.
  // Synthetic tree layout with an expired equal root and a newer right child.
  let position = 1200
  let data = FixedArray::make(position + config.max_match_length, b'a')
  let left_child = FixedArray::make(data.length(), -1)
  let right_child = FixedArray::make(data.length(), -1)
  let root = 0
  right_child[root] = position - 1008
  let lengths : Array[Int32] = []
  let distances : Array[Int32] = []
  brotli_bounded_suffix_tree_collect_matches(
    data, left_child, right_child, root, position, config, lengths, distances, 0,
  )
  assert_eq(lengths.length(), 1)
  assert_eq(lengths[0], config.max_match_length)
  assert_eq(distances[0], 1008)
}

///|
test "suffix tree replaces equal prefixes and stays in-window on long runs" {
  let config = brotli_bounded_shortest_path_config(
    brotli_four_byte_hash_config(
      brotli_high_quality_hash_config_for_quality(11, window_bits=10),
    ),
  )
  // A repetitive run longer than max_backward_distance + max_match_checks
  // previously built a right-skewed chain of expired equal roots that could
  // exhaust `checks` before reaching any in-window descendant.
  let len = 1500
  let data = FixedArray::make(len + config.max_match_length, b'a')
  let table = brotli_bounded_suffix_tree_match_table(data, config)
  for pos in [1008, 1200, 1499] {
    let from = table.offsets[pos]
    let to = table.offsets[pos + 1]
    assert_true(to > from)
    assert_eq(table.lengths[from], config.max_match_length)
    assert_eq(table.distances[from], 1)
  }
}

///|
test "suffix collect traverses expired chains past max_match_checks up to depth cap" {
  let config = brotli_bounded_shortest_path_config(
    brotli_four_byte_hash_config(
      brotli_high_quality_hash_config_for_quality(11, window_bits=10),
    ),
  )
  // Chain `config.max_match_checks` (32) expired roots ahead of one in-window
  // descendant so a single shared counter would stop before finding it.
  let position = 1200
  let data = FixedArray::make(position + config.max_match_length, b'a')
  let left_child = FixedArray::make(data.length(), -1)
  let right_child = FixedArray::make(data.length(), -1)
  let expired_chain = config.max_match_checks
  for i in 0..<(expired_chain - 1) {
    right_child[i] = i + 1
  }
  right_child[expired_chain - 1] = position - 1008
  let lengths : Array[Int32] = []
  let distances : Array[Int32] = []
  brotli_bounded_suffix_tree_collect_matches(
    data, left_child, right_child, 0, position, config, lengths, distances, 0,
  )
  assert_eq(lengths.length(), 1)
  assert_eq(lengths[0], config.max_match_length)
  assert_eq(distances[0], 1008)

  // A chain of `max_match_checks * 2 + 1` expired nodes exhausts `max_visits`
  // before reaching an in-window descendant past the depth cap.
  let over_cap = config.max_match_checks * 2 + 1
  let right_over = FixedArray::make(data.length(), -1)
  for i in 0..<(over_cap - 1) {
    right_over[i] = i + 1
  }
  right_over[over_cap - 1] = position - 1008
  let capped_lengths : Array[Int32] = []
  let capped_distances : Array[Int32] = []
  brotli_bounded_suffix_tree_collect_matches(
    data, left_child, right_over, 0, position, config, capped_lengths, capped_distances,
    0,
  )
  assert_eq(capped_lengths.length(), 0)
}

///|
test "suffix insert prunes expired monotonic spines under small windows" {
  let config = brotli_bounded_shortest_path_config(
    brotli_four_byte_hash_config(
      brotli_high_quality_hash_config_for_quality(11, window_bits=10),
    ),
  )
  // Emit 100 strictly ascending 32-byte records: 68 expired (> max_insert_checks
  // = 64) and 31 in-window (< max_match_checks = 32). Without evicting expired
  // ancestors, the expired spine exhausts max_insert_checks and drops late
  // in-window records before they can be inserted.
  let unique_count = 100
  let stride = 32
  let base_len = unique_count * stride
  let data = FixedArray::make(base_len + stride, b'\x00')
  for i in 0..<unique_count {
    let off = i * stride
    data[off] = ((i >> 8) & 255).to_byte()
    data[off + 1] = (i & 255).to_byte()
    for j in 2..<stride {
      data[off + j] = (0x40 + j % 30).to_byte()
    }
  }
  // Copy the last record (distance 32, well inside the 1008-byte window) at the end.
  for j in 0..<stride {
    data[base_len + j] = data[base_len - stride + j]
  }
  let table = brotli_bounded_suffix_tree_match_table(data, config)
  let from = table.offsets[base_len]
  let to = table.offsets[base_len + 1]
  let mut found = false
  for i in from..<to {
    assert_true(table.distances[i] > 0 && table.distances[i] <= 1008)
    if table.distances[i] == stride && table.lengths[i] >= stride {
      found = true
    }
  }
  assert_true(found)
}

///|
fn assert_suffix_bst_inorder(
  data : FixedArray[Byte],
  left_child : FixedArray[Int32],
  right_child : FixedArray[Int32],
  root : Int32,
  max_match_length : Int32,
  expected_nodes : Array[Int32],
) -> Unit raise {
  let visited = FixedArray::make(data.length(), false)
  let order : Array[Int32] = []
  let stack : Array[Int32] = []
  let mut cur = root
  while cur >= 0 || stack.length() > 0 {
    while cur >= 0 {
      assert_false(visited[cur])
      visited[cur] = true
      stack.push(cur)
      cur = left_child[cur]
    }
    let node = stack.pop().unwrap()
    order.push(node)
    cur = right_child[node]
  }
  assert_eq(order.length(), expected_nodes.length())
  for i in 0..<expected_nodes.length() {
    assert_eq(order[i], expected_nodes[i])
  }
  for i in 1..<order.length() {
    let (_, cmp) = brotli_suffix_tree_compare(
      data,
      order[i - 1],
      order[i],
      max_match_length,
    )
    assert_true(cmp < 0)
  }
}

///|
test "suffix insert Hibbard eviction preserves BST invariants across 0/1/2-child cases" {
  let config = brotli_bounded_shortest_path_config(
    brotli_four_byte_hash_config(
      brotli_high_quality_hash_config_for_quality(11, window_bits=10),
    ),
  )
  // Layout distinct 1-byte keys at chosen positions (window = 1008, insert at 1200):
  // expired node at 10 (key 'm'); in-window nodes at 500 ('d'), 600 ('r'),
  // 700 ('o'), 800 ('p'), 900 ('t'), 1200 ('n').
  let data = FixedArray::make(1200 + config.max_match_length, b'z')
  data[10] = b'm'
  data[500] = b'd'
  data[600] = b'r'
  data[700] = b'o'
  data[800] = b'p'
  data[900] = b't'
  data[1200] = b'n'

  // Case 1: 0-child expired root is evicted and replaced by `position`.
  let l0 = FixedArray::make(data.length(), -1)
  let r0 = FixedArray::make(data.length(), -1)
  let root0 = brotli_bounded_suffix_tree_insert(data, l0, r0, 10, 1200, config)
  assert_eq(root0, 1200)
  assert_eq(l0[10], -1)
  assert_eq(r0[10], -1)
  assert_suffix_bst_inorder(data, l0, r0, root0, config.max_match_length, [1200])

  // Case 2: 1-child expired root (left-only and right-only) splices out cleanly.
  let l1 = FixedArray::make(data.length(), -1)
  let r1 = FixedArray::make(data.length(), -1)
  l1[10] = 500
  let root1 = brotli_bounded_suffix_tree_insert(data, l1, r1, 10, 1200, config)
  assert_eq(root1, 500)
  assert_eq(l1[10], -1)
  assert_suffix_bst_inorder(data, l1, r1, root1, config.max_match_length, [
    500, 1200,
  ])

  let l1r = FixedArray::make(data.length(), -1)
  let r1r = FixedArray::make(data.length(), -1)
  r1r[10] = 600
  let root1r = brotli_bounded_suffix_tree_insert(
    data, l1r, r1r, 10, 1200, config,
  )
  assert_eq(root1r, 600)
  assert_eq(r1r[10], -1)
  assert_suffix_bst_inorder(data, l1r, r1r, root1r, config.max_match_length, [
    1200, 600,
  ])

  // Case 3: 2-child expired root where successor is the direct right child (`succ == right`).
  let l2a = FixedArray::make(data.length(), -1)
  let r2a = FixedArray::make(data.length(), -1)
  l2a[10] = 500 // 'd'
  r2a[10] = 600 // 'r' (no left child)
  r2a[600] = 900 // 't'
  let root2a = brotli_bounded_suffix_tree_insert(
    data, l2a, r2a, 10, 1200, config,
  )
  assert_eq(root2a, 600)
  assert_eq(l2a[10], -1)
  assert_eq(r2a[10], -1)
  assert_suffix_bst_inorder(data, l2a, r2a, root2a, config.max_match_length, [
    500, 1200, 600, 900,
  ])

  // Case 4: 2-child expired root where successor is deeper (`succ != right`)
  // and has a non-empty `right_child[succ]` that must be reattached to `succ_parent`.
  let l2b = FixedArray::make(data.length(), -1)
  let r2b = FixedArray::make(data.length(), -1)
  l2b[10] = 500 // 'd'
  r2b[10] = 600 // 'r'
  l2b[600] = 700 // 'o' (in-order successor of 10)
  r2b[700] = 800 // 'p' (right child of successor)
  r2b[600] = 900 // 't'
  let root2b = brotli_bounded_suffix_tree_insert(
    data, l2b, r2b, 10, 1200, config,
  )
  assert_eq(root2b, 700)
  assert_eq(l2b[10], -1)
  assert_eq(r2b[10], -1)
  assert_eq(l2b[600], 800)
  assert_suffix_bst_inorder(data, l2b, r2b, root2b, config.max_match_length, [
    500, 1200, 700, 800, 600, 900,
  ])

  // Case 5: non-root `compare == 0` in-place replacement preserves both subtrees
  // and clears the replaced node's pointers.
  let eq_data = FixedArray::make(1200 + config.max_match_length, b'm')
  eq_data[500] = b'a' // root 'a' < 'm'
  eq_data[600] = b'g' // left child of 700 ('g' < 'm')
  eq_data[650] = b'z' // right child of 700 ('z' > 'm')
  // Positions 700 and 1200 both have `max_match_length` consecutive 'm' bytes.
  let leq = FixedArray::make(eq_data.length(), -1)
  let req = FixedArray::make(eq_data.length(), -1)
  req[500] = 700
  leq[700] = 600
  req[700] = 650
  let rooteq = brotli_bounded_suffix_tree_insert(
    eq_data, leq, req, 500, 1200, config,
  )
  assert_eq(rooteq, 500)
  assert_eq(req[500], 1200)
  assert_eq(leq[1200], 600)
  assert_eq(req[1200], 650)
  assert_eq(leq[700], -1)
  assert_eq(req[700], -1)
  assert_suffix_bst_inorder(
    eq_data,
    leq,
    req,
    rooteq,
    config.max_match_length,
    [500, 600, 1200, 650],
  )
}
