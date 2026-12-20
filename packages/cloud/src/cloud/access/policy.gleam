import cloud/compute/box
import cloud/storage
import eyg/interpreter/evaluation
import eyg/interpreter/simple_debug
import gleam/bit_array
import gleam/result
import touch_grass/harness/computer
import touch_grass/policy
import touch_grass/source
import unixfs/mfs

// pub fn check() -> Nil {
//   policy.type_
//   todo
// }

pub fn unrestricted(effects) {
  policy.unrestricted(effects)
}

/// The box's policy with the name, from its file in `/_box/policies` at the box's latest revision.
pub fn load_policy(context, box, name) {
  let file = "/_box/policies/" <> name
  let invalid = fn(reason) {
    box.Invalid(["The policy " <> name <> " " <> reason])
  }
  use #(_, _, root) <- result.try(box.head(context, box))
  use path <- result.try(
    mfs.path(file) |> result.replace_error(invalid("is not a file name")),
  )
  use read <- result.try(
    storage.run(context, mfs.read(root, path)) |> result.map_error(box.Failed),
  )
  use bytes <- result.try(read |> result.replace_error(invalid("is missing")))
  use code <- result.try(
    bit_array.to_string(bytes) |> result.replace_error(invalid("is not text")),
  )
  use source <- result.try(
    source.parse(code, source.Host(file))
    |> result.map_error(fn(reason) { invalid("does not parse: " <> reason) }),
  )
  let rules = computer.policy_spec()
  case loop(policy.prepare_source(source, rules)) {
    Ok(policy) -> Ok(policy)
    Error(reason) -> Error(invalid("is not valid: " <> reason))
  }
}

fn loop(returned) {
  case returned {
    evaluation.Done(value) -> value
    evaluation.Conclude(break:, resume: _) ->
      Error(simple_debug.describe(break.0))
  }
}
