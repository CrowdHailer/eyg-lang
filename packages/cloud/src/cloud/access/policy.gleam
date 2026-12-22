import cloud/compute/box
import cloud/compute/effects
import cloud/storage
import eyg/interpreter/cast
import eyg/interpreter/expression
import eyg/interpreter/simple_debug
import gleam/bit_array
import gleam/result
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
  use value <- result.try(
    expression.execute(source, [])
    |> result.map_error(fn(debug) {
      invalid("is not valid: " <> simple_debug.describe(debug.0))
    }),
  )
  // Older policies have no browser field. Keep their original effects
  // and leave Browser out of both inference and dispatch.
  let rules = case cast.field("browser", Ok, value) {
    Ok(_) -> effects.policy_spec()
    Error(_) -> effects.computer_policy_spec()
  }
  policy.decode_policy(rules, value)
  |> result.map_error(fn(reason) {
    invalid("is not valid: " <> simple_debug.describe(reason))
  })
}
