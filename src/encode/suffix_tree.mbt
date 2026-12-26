///|
fn brotli_suffix_tree_compare(
  data : FixedArray[Byte],
  left_pos : Int32,
  right_pos : Int32,
  max_match_length : Int32,
) -> (Int32, Int32) {
  let len = data.length()
  let mut matched = 0
  while matched < max_match_length &&
        left_pos + matched < len &&
        right_pos + matched < len &&
        data[left_pos + matched] == data[right_pos + matched] {
    matched += 1
  }
  if matched >= max_match_length {
    return (matched, 0)
  }
  let left_index = left_pos + matched
  let right_index = right_pos + matched
  if left_index >= len && right_index >= len {
    (matched, 0)
  } else if left_index >= len {
    (matched, -1)
  } else if right_index >= len {
    (matched, 1)
  } else if data[left_index].to_int() < data[right_index].to_int() {
    (matched, -1)
  } else {
    (matched, 1)
  }
}

///|
fn brotli_bounded_suffix_tree_insert(
  data : FixedArray[Byte],
  left_child : FixedArray[Int32],
  right_child : FixedArray[Int32],
  root : Int32,
  position : Int32,
  config : BrotliHashConfig,
) -> Int32 {
  if root < 0 {
    return position
  }
  let mut new_root = root
  let mut parent = -1
  let mut parent_is_left = false
  let mut node = root
  let mut checks = 0
  let max_insert_checks = config.max_match_checks * 2
  while node >= 0 && checks < max_insert_checks {
    // Lazily evict expired nodes along the search path (0-, 1-, or 2-child
    // BST deletion using pure pointer walks and zero byte comparisons). Each
    // node can be evicted at most once over the entire input, and Hibbard
    // deletion never increases the depth of remaining nodes, keeping
    // small-window trees from accumulating deep expired ancestor chains.
    if position - node > config.max_backward_distance {
      let left = left_child[node]
      let right = right_child[node]
      let replacement = if left < 0 {
        right
      } else if right < 0 {
        left
      } else {
        let mut succ_parent = node
        let mut succ = right
        while left_child[succ] >= 0 {
          succ_parent = succ
          succ = left_child[succ]
        }
        if succ_parent != node {
          left_child[succ_parent] = right_child[succ]
          right_child[succ] = right
        }
        left_child[succ] = left
        succ
      }
      left_child[node] = -1
      right_child[node] = -1
      if parent < 0 {
        new_root = replacement
      } else if parent_is_left {
        left_child[parent] = replacement
      } else {
        right_child[parent] = replacement
      }
      node = replacement
      continue
    }
    let (_, compare) = brotli_suffix_tree_compare(
      data,
      position,
      node,
      config.max_match_length,
    )
    if compare == 0 {
      // `position` shares the full `max_match_length` prefix with `node` and
      // is strictly newer, so it dominates `node` for every future query and
      // preserves the exact BST ordering for both subtrees. Replace in-place
      // instead of growing a right-skewed chain of equal suffixes.
      left_child[position] = left_child[node]
      right_child[position] = right_child[node]
      if node != position {
        left_child[node] = -1
        right_child[node] = -1
      }
      if parent < 0 {
        return position
      } else if parent_is_left {
        left_child[parent] = position
      } else {
        right_child[parent] = position
      }
      return new_root
    } else if compare < 0 {
      if left_child[node] < 0 {
        left_child[node] = position
        return new_root
      }
      parent = node
      parent_is_left = true
      node = left_child[node]
    } else {
      if right_child[node] < 0 {
        right_child[node] = position
        return new_root
      }
      parent = node
      parent_is_left = false
      node = right_child[node]
    }
    checks += 1
  }
  if node < 0 {
    if parent < 0 {
      return position
    } else if parent_is_left {
      left_child[parent] = position
    } else {
      right_child[parent] = position
    }
  }
  new_root
}

///|
fn brotli_bounded_suffix_tree_collect_matches(
  data : FixedArray[Byte],
  left_child : FixedArray[Int32],
  right_child : FixedArray[Int32],
  root : Int32,
  position : Int32,
  config : BrotliHashConfig,
  lengths : Array[Int32],
  distances : Array[Int32],
  start : Int32,
) -> Unit {
  let mut node = root
  let mut in_window_checks = 0
  let mut visited = 0
  // `insert` allows a leaf at depth `max_match_checks * 2`, so a full
  // root-to-leaf path can contain `max_match_checks * 2 + 1` nodes.
  let max_visits = config.max_match_checks * 2 + 1
  while node >= 0 &&
        in_window_checks < config.max_match_checks &&
        visited < max_visits {
    let (match_length, compare) = brotli_suffix_tree_compare(
      data,
      position,
      node,
      config.max_match_length,
    )
    let distance = position - node
    let in_window = distance > 0 && distance <= config.max_backward_distance
    if in_window {
      brotli_record_flat_hash_match(
        lengths,
        distances,
        start,
        match_length,
        distance,
        config.min_match_length,
      )
      in_window_checks += 1
    }
    visited += 1
    if compare < 0 {
      node = left_child[node]
    } else if compare > 0 || !in_window {
      // Equal suffixes live on the right in pre-existing / synthetic trees;
      // an expired node may still have a more recent, usable match below it.
      node = right_child[node]
    } else {
      return
    }
  }
}

///|
/// Compressed-sparse-row match table. The candidates for position `i` live at
/// `lengths[offsets[i]:offsets[i + 1]]` and the parallel slice of `distances`.
///
/// The DP visits every position of the input, so a per-position
/// `Array[BrotliHashMatchCandidate]` would allocate one array object per byte
/// (plus one struct per candidate). Three flat buffers keep the object count
/// constant regardless of input length.
priv struct BrotliSuffixMatchTable {
  offsets : FixedArray[Int32]
  lengths : Array[Int32]
  distances : Array[Int32]
}

///|
fn brotli_bounded_suffix_tree_match_table(
  data : FixedArray[Byte],
  config : BrotliHashConfig,
) -> BrotliSuffixMatchTable {
  let len = data.length()
  let offsets = FixedArray::make(len + 1, 0)
  let lengths : Array[Int32] = []
  let distances : Array[Int32] = []
  let left_child = FixedArray::make(len, -1)
  let right_child = FixedArray::make(len, -1)
  let mut root = -1
  for position in 0..<len {
    let start = lengths.length()
    offsets[position] = start
    if root >= 0 {
      brotli_bounded_suffix_tree_collect_matches(
        data, left_child, right_child, root, position, config, lengths, distances,
        start,
      )
    }
    root = brotli_bounded_suffix_tree_insert(
      data, left_child, right_child, root, position, config,
    )
  }
  offsets[len] = lengths.length()
  { offsets, lengths, distances, }
}
