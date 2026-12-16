import cloud/compute/box
import cloud/compute/execute
import cloud/storage
import eyg/interpreter/evaluation
import gleam/bit_array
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

// TODO return box error
pub fn load_policy(context, box, name) {
  let assert Ok(#(_, _, root)) = box.head(context, box)
  let assert Ok(path) = mfs.path("/_box/policies/" <> name)
  let assert Ok(Ok(bytes)) = storage.run(context, mfs.read(root, path))
  let assert Ok(code) = bit_array.to_string(bytes)
  let assert Ok(source) =
    source.parse(code, source.Host("/_box/policies/" <> name))
  let rules = policy.match_rules(computer.effects(), execute.rules)
  let assert Ok(policy) = loop(policy.prepare_source(source, rules))
  let assert Ok(policy) = policy
  policy
}

fn loop(returned) {
  case returned {
    evaluation.Done(value) -> Ok(value)
    evaluation.Conclude(break:, resume: _) -> Error(break)
  }
}
