//// The content reference of a program: the CID of its encoded tree, as `#bafyrei…`.
//// The same program always has the same reference, and any change gives a new one.

import eyg/ir/cid
import eyg/parser
import gleam/result
import multiformats/cid/v1

@external(javascript, "./reference_ffi.mjs", "sha256")
pub fn sha256(bytes: BitArray) -> BitArray

pub fn of(code: String) -> Result(String, Nil) {
  use source <- result.try(
    parser.all_from_string(code) |> result.replace_error(Nil),
  )
  let hash = fn(bytes) { fn(k) { k(sha256(bytes)) } }
  Ok(cid.from_tree(source, hash)(fn(c) { v1.to_string(c) }))
}
